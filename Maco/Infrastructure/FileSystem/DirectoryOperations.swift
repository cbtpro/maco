import Darwin
import Foundation

protocol DirectoryOperating {
    /// Atomic, same-volume rename only. Never overwrites and never falls back to copying/deleting.
    func moveWithinVolume(from source: URL, to destination: URL) throws
}

struct LocalDirectoryOperations: DirectoryOperating {
    func moveWithinVolume(from source: URL, to destination: URL) throws {
        guard source.isFileURL, destination.isFileURL, source.standardizedFileURL.path != "/", destination.standardizedFileURL.path != "/",
              source.standardizedFileURL != destination.standardizedFileURL else { throw POSIXError(.EINVAL) }
        let from = open(source.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard from >= 0 else { throw failure() }
        defer { close(from) }
        let to = open(destination.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard to >= 0 else { throw failure() }
        defer { close(to) }
        var sourceStatus = stat(), targetStatus = stat()
        guard fstatat(from, source.lastPathComponent, &sourceStatus, AT_SYMLINK_NOFOLLOW) == 0,
              fstat(to, &targetStatus) == 0 else { throw failure() }
        guard sourceStatus.st_dev == targetStatus.st_dev else { throw POSIXError(.EXDEV) }
        guard renameatx_np(from, source.lastPathComponent, to, destination.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else { throw failure() }
    }

    private func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

/// Link operations do not know about migration records, applications, or cache profiles.
enum DirectoryLinks {
    static func create(at source: URL, destination: URL) throws {
        guard source.isFileURL, destination.isFileURL else { throw POSIXError(.EINVAL) }
        // symlink fails for any occupied name, including a dangling link.
        guard symlink(destination.path, source.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    static func matches(_ source: URL, destination: URL) -> Bool {
        guard source.isFileURL, destination.isFileURL else { return false }
        var item = stat()
        return lstat(source.path, &item) == 0 && item.st_mode & S_IFMT == S_IFLNK &&
            (try? FileManager.default.destinationOfSymbolicLink(atPath: source.path)) == destination.path
    }
    static func remove(at source: URL, expectedDestination: URL) throws {
        guard matches(source, destination: expectedDestination) else { throw POSIXError(.EINVAL) }
        // unlink cannot recursively delete a replacement directory.
        guard unlink(source.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
