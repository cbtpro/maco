import Foundation

/// Bounded local JSON-lines log. Callers provide operational metadata only, never bookmarks or file contents.
final class OperationLog {
    #if MACO_TEST_HOST
    static let shared = OperationLog(directory: FileManager.default.temporaryDirectory.appendingPathComponent("Maco-test-logs"))
    #else
    static let shared = OperationLog()
    #endif
    let url: URL
    // Multiple adapters may write the same log file in this process.
    private static let lock = NSLock()
    private let maximumBytes: Int
    init(directory: URL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs/Maco", isDirectory: true), maximumBytes: Int = 8 * 1024 * 1024) {
        url = directory.appendingPathComponent("migration.log"); self.maximumBytes = maximumBytes
    }
    @discardableResult
    func write(_ event: String, fields: [String: Any] = [:]) -> Bool {
        Self.lock.lock(); defer { Self.lock.unlock() }
        do {
            var object = SecurityAudit.fields(fields)
            object["event"] = SecurityAudit.text(event, maximumBytes: 192)
            object["timestamp"] = ISO8601DateFormatter().string(from: Date())
            object["pid"] = ProcessInfo.processInfo.processIdentifier
            var data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) + Data([10])
            if data.count > 64 * 1024 {
                data = try JSONSerialization.data(withJSONObject: ["event": object["event"]!, "timestamp": object["timestamp"]!, "pid": object["pid"]!, "truncated": true], options: [.sortedKeys]) + Data([10])
            }
            try SecurePrivateFile(directory: url.deletingLastPathComponent()).append(data, to: url.lastPathComponent, rotatingAt: maximumBytes)
            return true
        } catch {
            NSLog("Maco audit log write failed; private file safety checks or I/O failed.")
            return false
        }
    }
}
