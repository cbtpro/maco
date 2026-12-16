import Darwin
import Foundation

/// Keep the encoded keys stable: persisted feature records may already contain these locations.
struct DirectoryLocation: Codable, Equatable {
    let path: String
    let bookmark: Data?
    var readOnly: Bool? = nil
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
}

protocol DirectoryAccessProviding {
    func access(_ location: DirectoryLocation) throws -> () -> Void
}

enum DirectoryAccessError: Error { case missingBookmark, changedBookmark, unavailableInTestHost }

struct SecurityScopedDirectoryAccess: DirectoryAccessProviding {
    static func location(_ url: URL, readOnly: Bool = false) throws -> DirectoryLocation {
        guard url.isFileURL else { throw POSIXError(.EINVAL) }
        let options: URL.BookmarkCreationOptions = readOnly ? [.withSecurityScope, .securityScopeAllowOnlyReadAccess] : [.withSecurityScope]
        let data = try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
        return .init(path: url.standardizedFileURL.path, bookmark: data, readOnly: readOnly ? true : nil)
    }
    func access(_ location: DirectoryLocation) throws -> () -> Void {
        #if MACO_TEST_HOST
        throw DirectoryAccessError.unavailableInTestHost
        #else
        guard ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" else { throw DirectoryAccessError.unavailableInTestHost }
        guard let bookmark = location.bookmark else { throw DirectoryAccessError.missingBookmark }
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale, url.standardizedFileURL.path == location.path else { throw DirectoryAccessError.changedBookmark }
        let started = url.startAccessingSecurityScopedResource()
        // Balanced, idempotent release permits safe reuse by future callers.
        let release = DirectoryAccessRelease { if started { url.stopAccessingSecurityScopedResource() } }
        return { release.close() }
        #endif
    }
}

private final class DirectoryAccessRelease {
    private let lock = NSLock()
    private var action: (() -> Void)?
    init(_ action: @escaping () -> Void) { self.action = action }
    func close() { lock.lock(); let action = self.action; self.action = nil; lock.unlock(); action?() }
    deinit { close() }
}

/// Account home rather than the app container returned by sandbox-relative APIs.
enum UserDirectories {
    static var home: URL {
        let path = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
    }
}
