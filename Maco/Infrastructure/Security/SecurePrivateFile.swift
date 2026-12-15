import Darwin
import Foundation

/// For app-owned configuration and audit files, never for user migration trees.
/// Pin directory descriptors and use *at + NOFOLLOW so a rename/link swap cannot
/// redirect a write. Existing symlinks, hard links, devices and FIFOs fail closed.
struct SecurePrivateFile {
    let directory: URL
    func read(_ name: String, maximumBytes: Int) throws -> Data? {
        try withDirectory { directory in
            try checkName(name)
            let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { if errno == ENOENT { return nil }; throw SecurityValidationFailure.invalid }
            defer { close(fd) }
            let status = try validate(fd)
            guard maximumBytes > 0, status.st_size <= maximumBytes else { throw SecurityValidationFailure.invalid }
            var result = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let amount = Darwin.read(fd, &buffer, buffer.count)
                if amount == 0 { return result }
                if amount < 0 { if errno == EINTR { continue }; throw SecurityValidationFailure.invalid }
                guard result.count <= maximumBytes - amount else { throw SecurityValidationFailure.invalid }
                result.append(contentsOf: buffer.prefix(amount))
            }
        }
    }
    func readTail(_ name: String, maximumBytes: Int) throws -> (data: Data, offset: UInt64, metadata: stat)? {
        try withDirectory { directory in
            try checkName(name)
            let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { if errno == ENOENT { return nil }; throw SecurityValidationFailure.invalid }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true); defer { try? handle.close() }
            let metadata = try validate(fd)
            guard maximumBytes > 0 else { throw SecurityValidationFailure.invalid }
            let offset = UInt64(max(0, metadata.st_size - Int64(maximumBytes)))
            try handle.seek(toOffset: offset)
            return (try handle.read(upToCount: maximumBytes) ?? Data(), offset, metadata)
        }
    }
    func write(_ data: Data, to name: String, maximumBytes: Int) throws {
        guard data.count <= maximumBytes else { throw SecurityValidationFailure.invalid }
        try withDirectory { directory in
            try checkName(name); try validateExisting(directory, name)
            let temporary = ".maco-secure-" + UUID().uuidString
            let fd = openat(directory, temporary, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw SecurityValidationFailure.invalid }
            defer { close(fd); unlinkat(directory, temporary, 0) }
            _ = try validate(fd)
            try writeAll(data, fd)
            guard fsync(fd) == 0 else { throw SecurityValidationFailure.invalid }
            try validateExisting(directory, name)
            guard renameat(directory, temporary, directory, name) == 0, fsync(directory) == 0 else { throw SecurityValidationFailure.invalid }
        }
    }
    func append(_ data: Data, to name: String, rotatingAt maximumBytes: Int) throws {
        guard data.count <= 64 * 1024, maximumBytes > 0 else { throw SecurityValidationFailure.invalid }
        try withDirectory { directory in
            try checkName(name)
            // One directory lock spans opening, rotation and append, also between
            // separate helper processes; no writer holds a retired log descriptor.
            let lease = openat(directory, ".maco-audit.lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
            guard lease >= 0 else { throw SecurityValidationFailure.invalid }
            defer { close(lease) }
            _ = try validate(lease)
            let deadline = ProcessInfo.processInfo.systemUptime + 0.25
            while flock(lease, LOCK_EX | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK, ProcessInfo.processInfo.systemUptime < deadline else { throw SecurityValidationFailure.invalid }
                usleep(2_000)
            }
            defer { flock(lease, LOCK_UN) }
            try validateExisting(directory, name)
            var metadata = stat()
            if fstatat(directory, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0, metadata.st_size >= maximumBytes {
                try validateExisting(directory, name + ".1")
                guard renameat(directory, name, directory, name + ".1") == 0 else { throw SecurityValidationFailure.invalid }
            }
            let fd = openat(directory, name, O_CREAT | O_WRONLY | O_APPEND | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw SecurityValidationFailure.invalid }
            defer { close(fd) }
            _ = try validate(fd); try writeAll(data, fd)
        }
    }
    private func validate(_ fd: Int32) throws -> stat {
        var value = stat()
        guard fstat(fd, &value) == 0, value.st_mode & S_IFMT == S_IFREG,
              value.st_uid == geteuid(), value.st_nlink == 1 else { throw SecurityValidationFailure.invalid }
        if value.st_mode & 0o077 != 0 { guard fchmod(fd, 0o600) == 0 else { throw SecurityValidationFailure.invalid } }
        return value
    }
    private func validateExisting(_ directory: Int32, _ name: String) throws {
        var value = stat()
        if fstatat(directory, name, &value, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return }; throw SecurityValidationFailure.invalid
        }
        guard value.st_mode & S_IFMT == S_IFREG, value.st_uid == geteuid(), value.st_nlink == 1 else { throw SecurityValidationFailure.invalid }
    }
    private func checkName(_ name: String) throws {
        guard SecurityInput.displayName(name, maximumBytes: 240), ![".", ".."].contains(name),
              !name.contains("/"), !name.contains("\0") else { throw SecurityValidationFailure.invalid }
    }
    private func writeAll(_ data: Data, _ fd: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let amount = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if amount < 0, errno == EINTR { continue }
                guard amount > 0 else { throw SecurityValidationFailure.invalid }
                offset += amount
            }
        }
    }
    private func withDirectory<T>(_ work: (Int32) throws -> T) throws -> T {
        guard directory.isFileURL else { throw SecurityValidationFailure.invalid }
        var path = directory.standardizedFileURL.path
        // These are macOS system aliases, not caller-controlled directory links.
        for alias in ["/var/", "/tmp/"] where path.hasPrefix(alias) { path = "/private" + path; break }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 3, !parts.contains(where: { $0 == "." || $0 == ".." || $0.contains("\0") }) else { throw SecurityValidationFailure.invalid }
        // Open the nearest existing authorized ancestor directly: walking from
        // '/' would require directory-list access forbidden by App Sandbox.
        var ancestor = path, missing: [String] = []
        var metadata = stat()
        while lstat(ancestor, &metadata) != 0 {
            guard errno == ENOENT, ancestor != "/" else { throw SecurityValidationFailure.invalid }
            let url = URL(fileURLWithPath: ancestor)
            missing.append(url.lastPathComponent); ancestor = url.deletingLastPathComponent().path
        }
        guard metadata.st_mode & S_IFMT == S_IFDIR, ancestor.split(separator: "/").count >= 3 else { throw SecurityValidationFailure.invalid }
        var fd = open(ancestor, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw SecurityValidationFailure.invalid }
        defer { close(fd) }
        var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard fcntl(fd, F_GETPATH, &resolved) == 0, String(cString: resolved) == ancestor else { throw SecurityValidationFailure.invalid }
        for part in missing.reversed() {
            guard mkdirat(fd, part, 0o700) == 0 || errno == EEXIST else { throw SecurityValidationFailure.invalid }
            let child = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { throw SecurityValidationFailure.invalid }
            close(fd); fd = child
        }
        var value = stat()
        guard fstat(fd, &value) == 0, value.st_uid == geteuid() else { throw SecurityValidationFailure.invalid }
        if value.st_mode & 0o077 != 0 { guard fchmod(fd, 0o700) == 0 else { throw SecurityValidationFailure.invalid } }
        return try work(fd)
    }
}
