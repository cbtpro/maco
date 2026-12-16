import Foundation

/// Only authenticated local XPC peers expose this interface. Bookmarks never enter logs or Web APIs.
@objc protocol MacoDirectoryGrantXPC {
    func authorizeDirectories(_ data: Data, reply: @escaping (String?) -> Void)
}

struct SandboxDirectoryGrantError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// A receiving helper owns its own persistent bookmarks; the main app's app-scoped bookmarks
/// are not reusable credentials for another bundle identifier.
enum SandboxDirectoryGrants {
    static let maximumBytes = 1024 * 1024
    static let maximumLocations = 128
    private static let lock = NSLock()
    private static var store: SecurePrivateFile {
        .init(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Maco/DirectoryGrants", isDirectory: true))
    }

    static func decode(_ data: Data) throws -> [DirectoryLocation] {
        guard data.count <= maximumBytes else { throw invalid() }
        let values = try JSONDecoder().decode([DirectoryLocation].self, from: data)
        guard values.count <= maximumLocations,
              Set(values.map(\.path)).count == values.count,
              values.allSatisfy({ $0.bookmark != nil && $0.path.hasPrefix("/") &&
                  !$0.path.contains("\0") && $0.url.standardizedFileURL.path == $0.path }) else { throw invalid() }
        return values
    }

    /// Resolve a transient, implicitly scoped bookmark while the sender still holds its grant,
    /// then create a new persistent bookmark owned by this helper. Do not persist the wire token.
    static func install(_ data: Data) throws -> SandboxDirectoryLease {
        #if MACO_APP_STORE && !MACO_TEST_HOST
        let incoming = try decode(data)
        var local: [DirectoryLocation] = []
        for value in incoming {
            var stale = false
            let url = try URL(resolvingBookmarkData: value.bookmark!, options: [.withoutUI, .withoutMounting],
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            defer { url.stopAccessingSecurityScopedResource() }
            guard !stale, url.standardizedFileURL.path == value.path else { throw invalid() }
            local.append(try SecurityScopedDirectoryAccess.location(url, readOnly: value.readOnly == true))
        }
        lock.lock(); defer { lock.unlock() }
        let lease = try SandboxDirectoryLease(local)
        let encoded = try JSONEncoder().encode(local.sorted { $0.path < $1.path })
        guard encoded.count <= maximumBytes else { throw invalid() }
        try store.write(encoded, to: "directories.json", maximumBytes: maximumBytes)
        return lease
        #else
        return SandboxDirectoryLease()
        #endif
    }

    /// Each operation keeps an independent lease, including detached jobs after an XPC reply.
    static func acquire() throws -> SandboxDirectoryLease {
        #if MACO_APP_STORE && !MACO_TEST_HOST
        lock.lock(); let values: [DirectoryLocation]
        do { values = try saved(); lock.unlock() } catch { lock.unlock(); throw error }
        return try SandboxDirectoryLease(values)
        #else
        return SandboxDirectoryLease()
        #endif
    }

    private static func saved() throws -> [DirectoryLocation] {
        guard let data = try store.read("directories.json", maximumBytes: maximumBytes) else { return [] }
        return try decode(data)
    }

    private static func invalid() -> SandboxDirectoryGrantError {
        .init(message: "目录授权无效或已变化，请在 Maco 中重新授权目录。")
    }
}

final class SandboxDirectoryLease {
    private var releases: [() -> Void] = []
    init() {}
    init(_ locations: [DirectoryLocation]) throws {
        do {
            for value in locations { releases.append(try SecurityScopedDirectoryAccess().access(value)) }
        } catch {
            releases.reversed().forEach { $0() }; releases.removeAll(); throw error
        }
    }
    deinit { releases.reversed().forEach { $0() } }
}

enum SandboxDirectoryGrantClient {
    /// Called after connection.resume(). No UI, inferred permissions, or filesystem root discovery.
    /// Only bookmarks already granted through Maco's directory picker can be exported.
    static func authorize(_ connection: NSXPCConnection, additional: [DirectoryLocation] = []) async throws {
        #if MACO_APP_STORE && !MACO_TEST_HOST
        if let parent = Bundle.main.object(forInfoDictionaryKey: "MacoParentBundleIdentifier") as? String,
           Bundle.main.bundleIdentifier == parent + ".background-agent" { return }
        let required = additional.filter { $0.bookmark != nil }
        var candidates = required
        for key in ["migration_authorized_directories", "feature_authorized_directories"] {
            if let data = UserDefaults.standard.data(forKey: key) {
                guard data.count <= SandboxDirectoryGrants.maximumBytes else { throw DirectoryAccessError.changedBookmark }
                let saved = try JSONDecoder().decode([String: DirectoryLocation].self, from: data)
                candidates.append(contentsOf: saved.values)
            }
        }
        let unique = Dictionary(candidates.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        guard unique.count <= SandboxDirectoryGrants.maximumLocations else { throw DirectoryAccessError.changedBookmark }
        var releases: [() -> Void] = []
        defer { releases.reversed().forEach { $0() } }
        var exported: [DirectoryLocation] = []
        for value in unique.values.sorted(by: { $0.path < $1.path }) {
            do {
                releases.append(try SecurityScopedDirectoryAccess().access(value))
                // An empty option set deliberately includes an implicit scope for the receiving process.
                var stale = false
                let scoped = try URL(resolvingBookmarkData: value.bookmark!, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                     relativeTo: nil, bookmarkDataIsStale: &stale)
                guard !stale, scoped.standardizedFileURL.path == value.path else { throw DirectoryAccessError.changedBookmark }
                let bookmark = try scoped.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
                exported.append(.init(path: value.path, bookmark: bookmark, readOnly: value.readOnly))
            } catch {
                // Stale optional discovery grants must not disable unrelated operations.
                // A bookmark explicitly required by this operation must never be skipped.
                if required.contains(where: { $0.path == value.path }) { throw error }
            }
        }
        let data = try JSONEncoder().encode(exported)
        _ = try SandboxDirectoryGrants.decode(data)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = DirectoryGrantReply(continuation)
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ once.finish($0) }) as? MacoDirectoryGrantXPC else {
                once.finish(SandboxDirectoryGrantError(message: "辅助进程不支持目录授权，请更新完整安装包。")); return
            }
            proxy.authorizeDirectories(data) { error in
                once.finish(error.map { SandboxDirectoryGrantError(message: $0) })
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
                once.finish(SandboxDirectoryGrantError(message: "辅助进程目录授权超时，请重试。"))
            }
        }
        #endif
    }
}

private final class DirectoryGrantReply: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    init(_ continuation: CheckedContinuation<Void, Error>) { self.continuation = continuation }
    func finish(_ error: Error?) {
        lock.lock(); let value = continuation; continuation = nil; lock.unlock()
        if let error { value?.resume(throwing: error) } else { value?.resume() }
    }
}
