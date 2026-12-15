import Darwin
import Foundation

struct BoundedProcessOutput {
    var stdout: Data
    var stderr: Data
    var status: Int32
    var truncated: Bool
}
protocol BoundedProcessRunning: Sendable {
    func run(executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval,
             maximumBytes: Int, keepTail: Bool) throws -> BoundedProcessOutput
}
/// Fixed executable/argv are supplied by feature adapters; never runs a shell.
struct BoundedProcessRunner: BoundedProcessRunning {
    func run(executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval,
             maximumBytes: Int = 2 * 1024 * 1024, keepTail: Bool = false) throws -> BoundedProcessOutput {
        guard timeout > 0, timeout <= 120, maximumBytes > 0, maximumBytes <= 4 * 1024 * 1024 else { throw BoundedProcessFailure("进程限制无效。") }
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = executable; process.arguments = arguments; process.environment = environment
        process.standardInput = FileHandle.nullDevice; process.standardOutput = output; process.standardError = errors
        var out = Data(), err = Data(), truncated = false
        let handles = [output.fileHandleForReading, errors.fileHandleForReading]
        defer { handles.forEach { try? $0.close() } }
        for handle in handles { _ = fcntl(handle.fileDescriptor, F_SETFL, O_NONBLOCK) }
        try process.run()
        // Close the parent's writer ends so EOF is observable after the child exits.
        try? output.fileHandleForWriting.close(); try? errors.fileHandleForWriting.close()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        func stop() {
            guard process.isRunning else { return }
            process.terminate()
            let end = ProcessInfo.processInfo.systemUptime + 0.3
            while process.isRunning && ProcessInfo.processInfo.systemUptime < end { usleep(10_000) }
            if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
        }
        defer { stop() }
        var eof = [false, false]
        while !eof.allSatisfy({ $0 }) || process.isRunning {
            if ProcessInfo.processInfo.systemUptime >= deadline { throw BoundedProcessFailure("操作超时，已停止本次客户端进程；请检查容器引擎状态。") }
            var readAny = false
            for index in handles.indices where !eof[index] {
                var buffer = [UInt8](repeating: 0, count: 16 * 1024)
                let count = Darwin.read(handles[index].fileDescriptor, &buffer, buffer.count)
                if count == 0 { eof[index] = true }
                else if count > 0 {
                    readAny = true
                    if index == 0 { out.append(contentsOf: buffer.prefix(count)) } else { err.append(contentsOf: buffer.prefix(count)) }
                    if out.count + err.count > maximumBytes {
                        guard keepTail else { throw BoundedProcessFailure("返回数据超过上限，请缩小操作范围。") }
                        truncated = true
                        let half = maximumBytes / 2
                        if out.count > half { out = Data(out.suffix(half)) }
                        if err.count > half { err = Data(err.suffix(half)) }
                    }
                } else if errno != EAGAIN && errno != EINTR { throw BoundedProcessFailure("读取辅助进程输出失败。") }
            }
            if !readAny { usleep(10_000) }
        }
        process.waitUntilExit()
        return .init(stdout: out, stderr: err, status: process.terminationStatus, truncated: truncated)
    }
}

struct BoundedProcessFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
