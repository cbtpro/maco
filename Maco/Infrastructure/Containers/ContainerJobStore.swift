import Darwin
import Foundation

final class ContainerJobLease: @unchecked Sendable {
    private let fd: Int32
    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        fd = open(directory.appendingPathComponent("operations.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ContainerFailure("无法锁定容器任务目录。") }
        var status = stat()
        guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_uid == geteuid() else { close(fd); throw ContainerFailure("容器任务锁不是有效的当前用户文件。") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); throw ContainerFailure("已有容器操作正在执行，请查看任务结果后重试。") }
    }
    deinit { flock(fd, LOCK_UN); close(fd) }
}
struct ContainerJobStore: Sendable {
    let directory: URL
    var file: URL { directory.appendingPathComponent("jobs.json") }
    func load() throws -> [ContainerJob] {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 { if errno == ENOENT { return [] }; throw ContainerFailure("无法读取容器任务记录。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true); defer { try? handle.close() }
        var status = stat()
        guard fstat(fd, &status) == 0, status.st_uid == geteuid(), status.st_mode & S_IFMT == S_IFREG, status.st_size <= 256 * 1024 else { throw ContainerFailure("容器任务记录格式无效，原文件已保留。") }
        let jobs = try ContainerWire.decode([ContainerJob].self, handle.readToEnd() ?? Data())
        guard jobs.count <= 20, Set(jobs.map(\.id)).count == jobs.count,
              jobs.allSatisfy({ $0.containerIDs.count <= 50 && $0.containerIDs.allSatisfy(ContainerDecoding.validID) && $0.results.count <= 50 }) else { throw ContainerFailure("容器任务记录格式无效，原文件已保留。") }
        return jobs
    }
    func save(_ jobs: [ContainerJob]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard directory.resolvingSymlinksInPath().path == directory.standardizedFileURL.path,
              !FileManager.default.fileExists(atPath: file.path) || file.resolvingSymlinksInPath().path == file.path else { throw ContainerFailure("容器任务存储路径无效。") }
        var values = Array(jobs.prefix(20)), data = try ContainerWire.encode(values)
        while data.count > 256 * 1024 && values.count > 1 { values.removeLast(); data = try ContainerWire.encode(values) }
        guard data.count <= 256 * 1024 else { throw ContainerFailure("容器任务记录超过上限。") }
        try data.write(to: file, options: .atomic); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    func recoverInterrupted() throws -> [ContainerJob] {
        // A free lease proves there is no other worker executing a lifecycle transaction.
        guard let lease = try? ContainerJobLease(directory: directory) else { return try load() }
        defer { withExtendedLifetime(lease) {} }
        var jobs = try load(), changed = false
        for index in jobs.indices where ["queued", "running"].contains(jobs[index].state) {
            jobs[index].state = "interrupted"; jobs[index].finishedAt = Date(); changed = true
        }
        if changed { try save(jobs) }
        return jobs
    }
}
