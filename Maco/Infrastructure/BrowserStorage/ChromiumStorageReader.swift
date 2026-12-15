import Darwin
import Foundation

struct ChromiumStorageReader {
    let executable: URL
    func read(source: URL) throws -> OpenAIBrowserStorage {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw BrowserStorageError.readerMissing }
        try checkUnlocked(source)
        let files = try inventory(source)
        let data = try run(source) // Native reader uses a bounded in-memory LevelDB environment, with no source writes.
        guard let value = try? JSONDecoder().decode(OpenAIBrowserStorage.self, from: data) else { throw BrowserStorageError.invalidData }
        try value.validate()
        // A browser started during the subprocess must not result in an apparently current import.
        try checkUnlocked(source)
        guard try inventory(source) == files else { throw BrowserStorageError.changed }
        return value
    }
    private struct File: Equatable { let name: String; let size: Int; let modified: Date }
    private func inventory(_ source: URL) throws -> [File] {
        do {
            let names = try FileManager.default.contentsOfDirectory(atPath: source.path)
            var result: [File] = [], total = 0
            for name in names.sorted() where name == "CURRENT" || name.range(of: #"^(MANIFEST-[0-9]+|[0-9]+\.(ldb|sst|log))$"#, options: .regularExpression) != nil {
                let values = try source.appendingPathComponent(name).resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize,
                      let modified = values.contentModificationDate else { throw BrowserStorageError.invalidData }
                total += size
                guard result.count < 4096, size <= 64 * 1024 * 1024, total <= 128 * 1024 * 1024 else { throw BrowserStorageError.tooLarge }
                result.append(.init(name: name, size: size, modified: modified))
            }
            guard result.contains(where: { $0.name == "CURRENT" }) else { throw BrowserStorageError.invalidData }
            return result
        } catch let error as BrowserStorageError { throw error }
        catch { throw BrowserStorageError.permission }
    }
    private func checkUnlocked(_ source: URL) throws {
        let path = source.appendingPathComponent("LOCK").path
        if !FileManager.default.fileExists(atPath: path) { return }
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw BrowserStorageError.permission }
        defer { Darwin.close(fd) }
        var query = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
        guard fcntl(fd, F_GETLK, &query) == 0 else { throw BrowserStorageError.permission }
        guard query.l_type == F_UNLCK else { throw BrowserStorageError.running }
    }
    private func run(_ directory: URL) throws -> Data {
        let process = Process(), output = Pipe()
        process.executableURL = executable; process.arguments = [directory.path]
        process.standardOutput = output; process.standardError = FileHandle.nullDevice
        try process.run()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        let deadline = Date().addingTimeInterval(10)
        timer.schedule(deadline: .now(), repeating: .milliseconds(100))
        timer.setEventHandler {
            guard process.isRunning else { return }
            var usage = rusage_info_v4()
            let status = withUnsafeMutablePointer(to: &usage) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(process.processIdentifier, RUSAGE_INFO_V4, $0) }
            }
            if Date() >= deadline || (status == 0 && usage.ri_phys_footprint > 256 * 1024 * 1024) { process.terminate() }
        }; timer.resume()
        defer { timer.cancel(); if process.isRunning { process.terminate() }; try? output.fileHandleForReading.close() }
        var data = Data()
        while let chunk = try output.fileHandleForReading.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard data.count + chunk.count <= 2 * 1024 * 1024 else { process.terminate(); throw BrowserStorageError.tooLarge }
            data.append(chunk)
        }
        process.waitUntilExit()
        switch process.terminationStatus {
        case 0: return data
        case 66: throw BrowserStorageError.empty
        case 67: throw BrowserStorageError.tooLarge
        case SIGTERM, SIGKILL, SIGXCPU: throw BrowserStorageError.timeout
        default: throw BrowserStorageError.invalidData
        }
    }
}
