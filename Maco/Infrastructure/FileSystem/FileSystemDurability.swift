import Darwin
import Foundation

/// The caller chooses when a transaction must flush. A failed flush does not undo prior operations.
enum FileSystemDurability {
    static func synchronize(_ url: URL, directory: Bool = false) throws {
        guard url.isFileURL else { throw POSIXError(.EINVAL) }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        if fsync(descriptor) != 0, !(directory && errno == EINVAL) {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
