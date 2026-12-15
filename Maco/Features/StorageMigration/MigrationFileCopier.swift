import Darwin
import Foundation

/// A bounded worker pool shares an aggregate budget; each worker owns one 1 MiB transfer buffer.
enum MigrationFileCopier {
    static func copy(_ source: URL, to destination: URL, manifest: MigrationManifest, budget: MigrationWorkBudget, resume: Bool = false, preferClones: Bool = false,
                     activity: (MigrationTransferActivity) -> Void = { _ in },
                     progress: (Int64, Int) -> Void, check: () throws -> Void) throws {
        let manager = FileManager.default
        var links = 0
        // Parents must exist before workers open children; permissions are restored only after joining.
        for kind in ["directory", "link"] {
            try manifest.forEach(kind: kind, order: .parentsFirst) { relative, entry in
                try check(); try budget.check(entry: true)
                let from = relative == "." ? source : source.appendingPathComponent(relative)
                let to = relative == "." ? destination : destination.appendingPathComponent(relative)
                switch entry.kind {
                case "directory":
                    if resume, manager.fileExists(atPath: to.path) {
                        var status = stat()
                        guard lstat(to.path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR, status.st_uid == geteuid() else { throw POSIXError(.EINVAL) }
                        guard chmod(to.path, status.st_mode | S_IWUSR | S_IXUSR) == 0 else { throw POSIXError(.EIO) }
                    } else {
                        try manager.createDirectory(at: to, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    }
                case "link":
                    guard try manager.destinationOfSymbolicLink(atPath: from.path) == entry.content else { throw MigrationFailure("文件属性在校验过程中发生变化。") }
                    if resume, (try? manager.destinationOfSymbolicLink(atPath: to.path)) == entry.content { }
                    else { try manager.createSymbolicLink(atPath: to.path, withDestinationPath: entry.content) }
                    try metadata(from, to, budget: budget)
                    try linkAttributes(from, to, budget: budget, check: check)
                    links += 1
                case "file": break
                default: throw MigrationFailure("目录包含套接字、设备或其他特殊文件，暂不支持通用迁移。")
                }
            }
        }
        let state = CopyPoolState(cursor: try manifest.index.cursor(kind: "file"), files: links)
        progress(0, links)
        let workers = max(1, min(4, budget.limits.copyWorkers))
        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
            while let (relative, entry) = state.next() {
                do {
                    try autoreleasepool {
                        try state.check(); try check()
                        state.reportActivity(relative, activity: activity)
                        try MigrationManifest.fileOperation(source.appendingPathComponent(relative), operation: "复制文件") {
                            try copyFile(source.appendingPathComponent(relative), to: destination.appendingPathComponent(relative),
                                entry: entry, buffer: &buffer, budget: budget, resume: resume, preferClones: preferClones,
                                cloned: { state.recordClone(bytes: $0) },
                                progress: { state.update(bytes: $0, progress: progress) }, check: { try state.check(); try check() })
                        }
                        state.update(completedFile: true, progress: progress)
                    }
                } catch {
                    MigrationLog.shared.write("copy.file_failed", fields: ["source": source.appendingPathComponent(relative).path, "destination": destination.appendingPathComponent(relative).path, "message": error.localizedDescription])
                    state.fail(error)
                }
            }
        }
        try state.check()
        if preferClones {
            MigrationLog.shared.write("copy.clones", fields: ["source": source.path, "destination": destination.path,
                "clonedFiles": state.clonedFiles, "clonedBytes": state.clonedBytes])
        }
        // Apply directory permissions only after their children, including read-only directories.
        try manifest.forEach(kind: "directory", order: .childrenFirst) { relative, _ in
            try check(); try budget.check(entry: true)
            try autoreleasepool {
                let from = relative == "." ? source : source.appendingPathComponent(relative)
                let to = relative == "." ? destination : destination.appendingPathComponent(relative)
                try metadata(from, to, budget: budget)
                try MigrationDurability.synchronize(to, directory: true)
            }
        }
        state.finishActivity(activity: activity)
    }

    private static func copyFile(_ from: URL, to: URL, entry: MigrationManifest.Entry, buffer: inout [UInt8],
                                 budget: MigrationWorkBudget, resume: Bool, preferClones: Bool, cloned: (Int64) -> Void,
                                 progress: (Int64) -> Void, check: () throws -> Void) throws {
        let input = try budget.performIO { open(from.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
        guard input >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(input) }
        var status = stat()
        guard fstat(input, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG, status.st_size == entry.bytes else {
            throw MigrationFailure("文件属性在校验过程中发生变化。")
        }
        var existing = stat()
        let hasPartial = resume && lstat(to.path, &existing) == 0
        if hasPartial {
            guard existing.st_mode & S_IFMT == S_IFREG, existing.st_uid == geteuid(), existing.st_nlink == 1,
                  existing.st_size <= entry.bytes else { throw POSIXError(.EINVAL) }
        }
        // Clone only regular files, never a directory tree or an existing partial file.
        // The open source descriptor prevents a replaced source path from redirecting the clone.
        // COW gives backup and data separate inodes; writes to data cannot alter the backup.
        if preferClones, !hasPartial {
            try check(); try budget.check()
            if try budget.performIO({ fclonefileat(input, AT_FDCWD, to.path, UInt32(CLONE_ACL)) }) == 0 {
                try metadata(from, to, budget: budget)
                try MigrationDurability.synchronize(to)
                try budget.check(entry: true)
                cloned(entry.bytes); progress(entry.bytes)
                return
            }
            let failure = errno
            // Unsupported/cross-volume files fall back. Permission/I/O/existing-path errors
            // must remain visible rather than being concealed by a second transfer attempt.
            guard failure == ENOTSUP || failure == EXDEV else {
                throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
            }
        }
        if hasPartial, existing.st_mode & S_IWUSR == 0 {
            let partial = open(to.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard partial >= 0 else { throw POSIXError(.EIO) }
            defer { close(partial) }
            var status = stat()
            guard fstat(partial, &status) == 0, status.st_ino == existing.st_ino, status.st_dev == existing.st_dev,
                  fchmod(partial, status.st_mode | S_IWUSR) == 0 else { throw POSIXError(.EIO) }
        }
        let output = try budget.performIO { open(to.path, (hasPartial ? O_RDWR : O_WRONLY | O_CREAT | O_EXCL) | O_NOFOLLOW | O_CLOEXEC, 0o600) }
        guard output >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(output) }
        _ = fcntl(input, F_NOCACHE, 1); _ = fcntl(output, F_NOCACHE, 1)
        var copied: Int64 = 0
        if hasPartial {
            var outputStatus = stat()
            guard fstat(output, &outputStatus) == 0, outputStatus.st_ino == existing.st_ino,
                  outputStatus.st_dev == existing.st_dev else { throw POSIXError(.EIO) }
            // A restart must revalidate every already-written byte before appending.
            var comparison = [UInt8](repeating: 0, count: buffer.count)
            while copied < existing.st_size {
                try check(); try budget.check()
                let amount = min(buffer.count, Int(existing.st_size - copied))
                let left = try buffer.withUnsafeMutableBytes { bytes in try budget.performIO { pread(input, bytes.baseAddress, amount, off_t(copied)) } }
                let right = try comparison.withUnsafeMutableBytes { bytes in try budget.performIO { pread(output, bytes.baseAddress, amount, off_t(copied)) } }
                // Compare the entire valid chunk with libc, avoiding per-byte
                // Swift collection iteration in unoptimized app builds.
                let matches = left == amount && right == amount && buffer.withUnsafeBytes { lhs in
                    comparison.withUnsafeBytes { rhs in memcmp(lhs.baseAddress!, rhs.baseAddress!, amount) == 0 }
                }
                guard matches else {
                    throw MigrationFailure("已写入数据与源文件不同，已停止继续迁移；所有副本保留。")
                }
                try budget.check(bytes: amount * 2)
                copied += Int64(amount); progress(Int64(amount))
            }
            guard lseek(input, off_t(copied), SEEK_SET) == copied, lseek(output, off_t(copied), SEEK_SET) == copied else { throw POSIXError(.EIO) }
        }
        while true {
            try check(); try budget.check()
            let count = try buffer.withUnsafeMutableBytes { bytes in try budget.performIO { Darwin.read(input, bytes.baseAddress, bytes.count) } }
            if count < 0 { if errno == EINTR { continue }; throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if count == 0 { break }
            try budget.check(bytes: count)
            var offset = 0
            while offset < count {
                let written = try buffer.withUnsafeBytes { bytes in try budget.performIO { Darwin.write(output, bytes.baseAddress!.advanced(by: offset), count - offset) } }
                if written < 0 { if errno == EINTR { continue }; throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                guard written > 0 else { throw POSIXError(.EIO) }
                offset += written
            }
            copied += Int64(count); progress(Int64(count))
        }
        guard copied == entry.bytes, try budget.performIO({ fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_METADATA)) }) == 0 else {
            throw MigrationFailure("文件内容或属性复制失败，原始数据保留。")
        }
        try budget.check(entry: true)
        guard try budget.performIO({ fsync(output) }) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private static func metadata(_ from: URL, _ to: URL, budget: MigrationWorkBudget) throws {
        guard try budget.performIO({ copyfile(from.path, to.path, nil, copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW)) }) == 0 else {
            throw MigrationFailure("文件内容或属性复制失败，原始数据保留。")
        }
    }

    /// copyfile may omit xattrs attached to the symlink itself. Never follow its target.
    private static func linkAttributes(_ from: URL, _ to: URL, budget: MigrationWorkBudget, check: () throws -> Void) throws {
        func failure(_ attribute: String, code: Int32) -> MigrationFailure {
            MigrationLog.shared.write("copy.link_attribute_failed", fields: ["source": from.path, "destination": to.path, "attribute": attribute, "errno": code])
            return MigrationFailure(L10n.format("符号链接扩展属性复制失败：%@\n属性：%@（%@）。原始数据保留。", from.path, attribute, String(cString: strerror(code))))
        }
        let count = try budget.performIO { listxattr(from.path, nil, 0, XATTR_NOFOLLOW) }
        guard count >= 0 else { throw failure("listxattr", code: errno) }
        guard count <= 1024 * 1024 else { throw failure("listxattr", code: E2BIG) }
        if count == 0 { return }
        var names = [CChar](repeating: 0, count: count)
        guard try budget.performIO({ listxattr(from.path, &names, count, XATTR_NOFOLLOW) }) == count else { throw failure("listxattr", code: EAGAIN) }
        for part in names.split(separator: 0) {
            let name = String(decoding: part.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            // Preserve OS-managed provenance through copyfile only, as in baseline comparisons.
            guard MigrationManifest.isComparableExtendedAttribute(name) else { continue }
            try autoreleasepool {
                try check(); try budget.check(entry: true)
                var status = stat()
                guard lstat(to.path, &status) == 0, status.st_mode & S_IFMT == S_IFLNK, status.st_uid == geteuid() else { throw failure(name, code: EINVAL) }
                let size = try budget.performIO { getxattr(from.path, name, nil, 0, 0, XATTR_NOFOLLOW) }
                guard size >= 0 else { throw failure(name, code: errno) }
                guard size <= 16 * 1024 * 1024 else { throw failure(name, code: E2BIG) }
                var value = Data(count: size)
                let read = try value.withUnsafeMutableBytes { bytes in try budget.performIO { getxattr(from.path, name, bytes.baseAddress, size, 0, XATTR_NOFOLLOW) } }
                guard read == size else { throw failure(name, code: read < 0 ? errno : EAGAIN) }
                let result = try value.withUnsafeBytes { bytes in try budget.performIO { setxattr(to.path, name, bytes.baseAddress, size, 0, XATTR_NOFOLLOW) } }
                guard result == 0 else { throw failure(name, code: errno) }
            }
        }
    }

    /// Cleanup is also bounded. Only regenerated Finder metadata is retried after ENOTEMPTY.
    static func removeOriginal(_ root: URL, budget: MigrationWorkBudget,
                               removeDirectory: (String) -> Int32 = { Darwin.rmdir($0) }, progress: (Int64, Int) -> Void) throws {
        func failure(_ url: URL, _ error: Error, remaining: [String] = []) -> MigrationFailure {
            MigrationLog.shared.write("cleanup.path_failed", fields: ["root": root.path, "path": url.path,
                "message": error.localizedDescription, "remaining": Array(remaining.prefix(8))])
            let detail = remaining.isEmpty ? "" : "\n" + L10n.format("目录仍有条目（最多 8 项）：%@。请停止写入该目录的程序后继续清理。", remaining.prefix(8).joined(separator: ", "))
            return MigrationFailure(L10n.format("清理内置原件失败：%@\n原因：%@。外置运行数据和备份保留，可修复后继续清理。", url.path, error.localizedDescription) + detail)
        }
        var rootStat = stat()
        guard lstat(root.path, &rootStat) == 0, (rootStat.st_mode & S_IFMT) == S_IFDIR, rootStat.st_uid == geteuid() else {
            throw failure(root, POSIXError(.EINVAL))
        }
        var bytes: Int64 = 0, files = 0
        func removeEmptyDirectory(_ url: URL, status: stat) throws {
            for attempt in 0..<4 {
                if try budget.performIO({ removeDirectory(url.path) }) == 0 { return }
                let code = errno
                guard code == ENOTEMPTY else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
                // Inspect a bounded set without deleting anything while this directory stream is open.
                let fd = try budget.performIO { open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
                guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                var opened = stat()
                guard fstat(fd, &opened) == 0, opened.st_dev == status.st_dev, opened.st_ino == status.st_ino,
                      opened.st_uid == geteuid(), let directory = fdopendir(fd) else { close(fd); throw POSIXError(.EIO) }
                var names: [String] = []
                do {
                    defer { closedir(directory) }
                    while names.count < 9 {
                        try budget.check()
                        errno = 0
                        guard let next = readdir(directory) else {
                            if errno != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                            break
                        }
                        let name = withUnsafePointer(to: &next.pointee.d_name) {
                            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
                        }
                        if name != "." && name != ".." { names.append(name) }
                    }
                }
                // New application data and other metadata remain intact. No unlimited rescan/delete loop.
                guard attempt < 3 else { throw failure(url, POSIXError(.ENOTEMPTY), remaining: names) }
                if names.isEmpty { continue } // A writer may already have removed its temporary entry.
                guard names == [".DS_Store"] else { throw failure(url, POSIXError(.ENOTEMPTY), remaining: names) }
                let metadata = url.appendingPathComponent(".DS_Store")
                var info = stat()
                if try budget.performIO({ lstat(metadata.path, &info) }) != 0 {
                    if errno == ENOENT { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                guard info.st_dev == rootStat.st_dev, info.st_uid == geteuid(),
                      MigrationManifest.isIgnoredMetadata(".DS_Store", mode: info.st_mode) else {
                    throw failure(url, POSIXError(.ENOTEMPTY), remaining: names)
                }
                if try budget.performIO({ unlink(metadata.path) }) != 0, errno != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                MigrationLog.shared.write("cleanup.finder_metadata_retry", fields: ["path": url.path, "attempt": attempt + 1])
            }
        }
        func remove(_ url: URL, depth: Int) throws {
            try budget.check(entry: true)
            guard depth < 128 else { throw MigrationFailure("目录层级过深，已停止迁移。") }
            do {
                var status = stat()
                guard try budget.performIO({ lstat(url.path, &status) }) == 0,
                      status.st_dev == rootStat.st_dev, status.st_uid == geteuid() else { throw POSIXError(.EIO) }
                if (status.st_mode & S_IFMT) == S_IFDIR {
                    let fd = try budget.performIO { open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
                    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    var adopted = false
                    defer { if !adopted { close(fd) } }
                    var opened = stat()
                    guard fstat(fd, &opened) == 0, opened.st_dev == status.st_dev, opened.st_ino == status.st_ino,
                          opened.st_uid == geteuid() else { throw POSIXError(.EIO) }
                    guard try budget.performIO({ fchmod(fd, status.st_mode | S_IWUSR | S_IXUSR) }) == 0 else { throw POSIXError(.EIO) }
                    guard let directory = fdopendir(fd) else { throw POSIXError(.EIO) }
                    adopted = true
                    do {
                        defer { closedir(directory) }
                        while true {
                            try budget.check()
                            errno = 0
                            guard let next = readdir(directory) else {
                                if errno != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                                break
                            }
                            let name = withUnsafePointer(to: &next.pointee.d_name) {
                                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
                            }
                            if name != "." && name != ".." { try autoreleasepool { try remove(url.appendingPathComponent(name), depth: depth + 1) } }
                        }
                    }
                    try removeEmptyDirectory(url, status: status)
                } else {
                    guard try budget.performIO({ unlink(url.path) }) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    if !MigrationManifest.isIgnoredMetadata(url.lastPathComponent, mode: status.st_mode) {
                        if (status.st_mode & S_IFMT) == S_IFREG { bytes += Int64(status.st_size) }
                        files += 1
                    }
                    progress(bytes, files)
                }
            } catch is CancellationError { throw CancellationError() }
            catch let error as MigrationFailure { throw error }
            catch { throw failure(url, error) }
        }
        try remove(root, depth: 0)
    }

}

private final class CopyPoolState {
    private let lock = NSRecursiveLock()
    private let cursor: MigrationManifestIndex.Cursor
    private var bytes: Int64 = 0
    private var files: Int
    private var failure: Error?
    private var lastActivity = -Double.infinity
    private var latestPath: String?
    func finishActivity(activity: (MigrationTransferActivity) -> Void) {
        lock.lock(); defer { lock.unlock() }
        if let latestPath { activity(.init(operation: .transferringFile, name: latestPath, finished: true)) }
    }
    func reportActivity(_ path: String, activity: (MigrationTransferActivity) -> Void) {
        lock.lock(); defer { lock.unlock() }
        latestPath = String(path.suffix(1024))
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastActivity >= 0.5 else { return }
        lastActivity = now
        activity(.init(operation: .transferringFile, name: String(path.suffix(1024))))
    }
    private(set) var clonedFiles = 0
    private(set) var clonedBytes: Int64 = 0
    func recordClone(bytes: Int64) {
        lock.lock(); defer { lock.unlock() }; clonedFiles += 1; clonedBytes += bytes
    }
    init(cursor: MigrationManifestIndex.Cursor, files: Int) {
        self.cursor = cursor; self.files = files
    }
    func next() -> (String, MigrationManifest.Entry)? {
        lock.lock(); defer { lock.unlock() }
        guard failure == nil else { return nil }
        do { return try cursor.next() } catch { failure = error; return nil }
    }
    func fail(_ error: Error) { lock.lock(); defer { lock.unlock() }; if failure == nil { failure = error } }
    func check() throws { lock.lock(); defer { lock.unlock() }; if let failure { throw failure } }
    func update(bytes delta: Int64 = 0, completedFile: Bool = false, progress: (Int64, Int) -> Void) {
        lock.lock(); defer { lock.unlock() }
        bytes += delta; if completedFile { files += 1 }
        progress(bytes, files)
    }
}

struct MigrationCacheCommand {
    let executable: URL
    let arguments: [String]
    let environment: [String: String]
    let title: String
    var isolatesNpmConfig = false
}

struct MigrationCacheEvent: Codable {
    let name: String
    let stage: String
    let detail: String
}

struct MigrationCacheTools {
    struct Npm { let node: URL; let cli: URL }
    var npm: Npm?
    var nvmScript: URL?

    static func discover(profile: MigrationProfile, source: URL) -> Self {
        var tools = Self()
        func trustedFile(_ path: URL, executable: Bool = false) -> URL? {
            let resolved = path.resolvingSymlinksInPath()
            var status = stat()
            guard lstat(resolved.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
                  status.st_uid == geteuid() || status.st_uid == 0, status.st_mode & 0o022 == 0,
                  !executable || FileManager.default.isExecutableFile(atPath: resolved.path) else { return nil }
            return resolved
        }
        if profile == .npmCache {
            let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: String($0)) }
            var bins = paths
            for versions in MigrationCatalog.sourcePaths(for: .nvmVersions) {
                let node = versions.appendingPathComponent("node")
                let versions = (try? FileManager.default.contentsOfDirectory(at: node, includingPropertiesForKeys: nil)) ?? []
                bins += versions.sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }.map { $0.appendingPathComponent("bin") }
            }
            bins += [URL(fileURLWithPath: "/opt/homebrew/bin"), URL(fileURLWithPath: "/usr/local/bin")]
            for bin in bins {
                guard let node = trustedFile(bin.appendingPathComponent("node"), executable: true),
                      let cli = trustedFile(bin.appendingPathComponent("npm")), cli.lastPathComponent == "npm-cli.js" else { continue }
                // Invoke the CLI with its Node explicitly; do not rely on /usr/bin/env or shell startup files.
                tools.npm = Npm(node: node, cli: cli)
                break
            }
        } else if profile == .nvmCache {
            for script in [source.deletingLastPathComponent().appendingPathComponent("nvm.sh"),
                           URL(fileURLWithPath: "/opt/homebrew/opt/nvm/nvm.sh"), URL(fileURLWithPath: "/usr/local/opt/nvm/nvm.sh")] {
                if let checked = trustedFile(script) { tools.nvmScript = checked; break }
            }
        }
        return tools
    }
}

/// Vendor commands own their cache formats. Direct deletion is a per-target fallback for missing commands only.
enum MigrationCacheCleaner {
    static func clean(_ request: MigrationRequest, tools: MigrationCacheTools, budget: MigrationWorkBudget,
                      execute: (MigrationCacheCommand) throws -> String,
                      progress: (Int64, Int) -> Void, event: (MigrationCacheEvent) -> Void, check: () throws -> Void) throws {
        guard let children = request.profile.rebuildableCachePaths else { throw MigrationFailure("此项目不支持删除后重新生成。") }
        let root = request.source
        // Validate every destructive target before invoking a command, including the no-command fallback.
        for child in children {
            let path = child == "." ? root : root.appendingPathComponent(child)
            var status = stat()
            if lstat(path.path, &status) != 0 {
                if errno == ENOENT { continue }; throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard status.st_uid == geteuid(), status.st_mode & S_IFMT == S_IFDIR,
                  path.resolvingSymlinksInPath().path == path.path else { throw MigrationFailure("缓存路径已变化，请重新扫描。") }
        }
        var environment = ["HOME": MigrationCatalog.home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"]
        func run(_ command: MigrationCacheCommand) throws -> String {
            try check()
            let args = (try? JSONSerialization.data(withJSONObject: command.arguments)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
            event(.init(name: "command.started", stage: command.title, detail: command.executable.path + " " + args))
            do {
                let output = try execute(command)
                event(.init(name: "command.completed", stage: command.title, detail: "exit=0"))
                return output
            } catch {
                event(.init(name: "command.failed", stage: command.title, detail: error.localizedDescription))
                throw error // A failure is never interpreted as absence of a cleanup command.
            }
        }
        var handled = Set<String>()
        if request.profile == .npmCache, let npm = tools.npm {
            environment["PATH"] = npm.node.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin"
            let common = [npm.cli.path, "--cache=" + root.path,
                          "--ignore-scripts", "--offline", "--no-audit", "--no-fund", "--logs-max=0", "--color=false"]
            let help = try run(.init(executable: npm.node, arguments: common + ["cache", "--help"], environment: environment, title: "正在检查 npm 清理命令", isolatesNpmConfig: true))
            guard help.contains("npm cache clean") else { throw MigrationFailure("无法识别 npm 清理命令能力，未改用目录删除。") }
            _ = try run(.init(executable: npm.node, arguments: common + ["cache", "clean", "--force"], environment: environment, title: "正在执行 npm 缓存清理", isolatesNpmConfig: true))
            handled.insert("_cacache")
            if help.contains("npm cache npx rm") {
                _ = try run(.init(executable: npm.node, arguments: common + ["cache", "npx", "rm", "--force"], environment: environment, title: "正在执行 npx 缓存清理", isolatesNpmConfig: true))
                handled.insert("_npx")
            }
        } else if request.profile == .nvmCache, let script = tools.nvmScript {
            environment["NVM_DIR"] = root.deletingLastPathComponent().path
            // nvm is a shell function. Source only the installed nvm.sh, never .zshrc/.bashrc;
            // paths are positional arguments, not interpolated shell program text.
            let program = ". \"$1\" --no-use || exit $?; [ \"$(nvm cache dir)\" = \"$2\" ] || exit 72; nvm cache clear"
            _ = try run(.init(executable: URL(fileURLWithPath: "/bin/bash"),
                             arguments: ["--noprofile", "--norc", "-c", program, "maco-cache-clean", script.path, root.path],
                             environment: environment, title: "正在执行 nvm 缓存清理"))
            handled.insert(".")
        }
        var bytes: Int64 = 0, files = 0
        for child in children where !handled.contains(child) {
            try check()
            let path = child == "." ? root : root.appendingPathComponent(child)
            var status = stat()
            if lstat(path.path, &status) != 0 {
                if errno == ENOENT { continue }; throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            event(.init(name: "delete.fallback", stage: "无对应清理命令，正在删除可重建缓存", detail: path.path))
            let previousBytes = bytes, previousFiles = files
            try MigrationFileCopier.removeOriginal(path, budget: budget) { value, count in
                bytes = previousBytes + value; files = previousFiles + count; progress(bytes, files)
            }
        }
    }
}
