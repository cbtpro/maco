import Darwin
import Foundation

enum CodexUsageQueryError: Error { case missing, timeout, unavailable }

/// A bounded, read-only app-server exchange. No threads, prompts, tools, login, or key export.
enum CodexUsageQuery {
    private static let queryLock = NSLock()
    static func read() throws -> Data {
        guard queryLock.try() else { throw CodexUsageQueryError.unavailable }
        defer { queryLock.unlock() }
        guard let executable = executable() else { throw CodexUsageQueryError.missing }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = executable
        process.arguments = ["app-server", "-c", "model_provider=\"openai\""]
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        let reader = ReplyReader(output.fileHandleForReading)
        try process.run()
        let deadline = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        deadline.schedule(deadline: .now() + 13)
        deadline.setEventHandler { if process.isRunning { process.terminate() } }
        deadline.resume()
        defer {
            deadline.cancel(); reader.close(); try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if process.isRunning { _ = kill(pid, SIGKILL) }
            }
            process.waitUntilExit()
        }
        func send(_ value: [String: Any]) throws {
            try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: value) + Data([10]))
        }
        try send(["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "maco_usage", "version": "1.0"],
                    "capabilities": ["explicitGatewayOauth": true]]])
        let initialized = try reader.reply(id: 1, timeout: 5)
        guard initialized["result"] != nil, initialized["error"] == nil else { throw CodexUsageQueryError.unavailable }
        try send(["method": "initialized", "params": [:]])
        try send(["id": 2, "method": "account/rateLimits/read", "params": [:]])
        let response = try reader.reply(id: 2, timeout: 8)
        guard response["error"] == nil, let result = response["result"] as? [String: Any], result["rateLimits"] != nil else {
            throw CodexUsageQueryError.unavailable
        }
        // Return usage only. Account identifiers and unrelated notifications never leave this process.
        return try JSONSerialization.data(withJSONObject: result.filter {
            ["rateLimits", "rateLimitsByLimitId", "ordinaryUsageAllowed"].contains($0.key)
        })
    }

    private static func executable() -> URL? {
        let fm = FileManager.default, home = FileManager.default.homeDirectoryForCurrentUser
        var candidates = ["/opt/homebrew/bin/codex", "/usr/local/bin/codex",
                          "/Applications/Codex.app/Contents/Resources/codex"].map { URL(fileURLWithPath: $0) }
        candidates += [home.appendingPathComponent(".local/bin/codex"), home.appendingPathComponent(".npm-global/bin/codex")]
        let versions = home.appendingPathComponent(".nvm/versions/node")
        let children = (try? fm.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil)) ?? []
        candidates += children.sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
            .prefix(64).map { $0.appendingPathComponent("bin/codex") }
        #if arch(arm64)
        let target = "aarch64-apple-darwin", package = "codex-darwin-arm64"
        #else
        let target = "x86_64-apple-darwin", package = "codex-darwin-x64"
        #endif
        for candidate in candidates where fm.isExecutableFile(atPath: candidate.path) {
            let actual = candidate.resolvingSymlinksInPath()
            if actual.pathExtension == "js" {
                let root = actual.deletingLastPathComponent().deletingLastPathComponent()
                let bases = [root.appendingPathComponent("node_modules/@openai/" + package + "/vendor"),
                             root.deletingLastPathComponent().appendingPathComponent(package + "/vendor"),
                             root.appendingPathComponent("vendor")]
                for base in bases {
                    for suffix in ["/bin/codex", "/codex/codex"] {
                        let native = base.appendingPathComponent(target + suffix)
                        if fm.isExecutableFile(atPath: native.path) { return native }
                    }
                }
            } else { return actual }
        }
        return nil
    }

    private final class ReplyReader {
        private let handle: FileHandle
        private let condition = NSCondition()
        private var buffer = Data(), total = 0, stopped = false
        private var replies: [Int: [String: Any]] = [:]
        init(_ handle: FileHandle) {
            self.handle = handle
            handle.readabilityHandler = { [weak self] source in self?.consume(source.availableData) }
        }
        private func consume(_ data: Data) {
            condition.lock(); defer { condition.broadcast(); condition.unlock() }
            total += data.count
            guard !data.isEmpty, total <= 1024 * 1024 else { stopped = true; return }
            buffer.append(data)
            guard buffer.count <= 256 * 1024 else { stopped = true; return }
            while let newline = buffer.firstIndex(of: 10) {
                let line = buffer.prefix(upTo: newline); buffer.removeSubrange(...newline)
                guard let value = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let id = value["id"] as? Int, id == 1 || id == 2 else { continue }
                replies[id] = value
            }
        }
        func reply(id: Int, timeout: TimeInterval) throws -> [String: Any] {
            condition.lock(); defer { condition.unlock() }
            let until = Date().addingTimeInterval(timeout)
            while replies[id] == nil && !stopped {
                if !condition.wait(until: until) { throw CodexUsageQueryError.timeout }
            }
            guard let value = replies.removeValue(forKey: id) else { throw CodexUsageQueryError.unavailable }
            return value
        }
        func close() { handle.readabilityHandler = nil }
    }
}
