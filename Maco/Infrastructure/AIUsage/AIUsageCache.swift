import Darwin
import Foundation

protocol AIUsageCacheReading {
    func loadRecords() throws -> [AIUsageKind: AIUsageRecord]
}

struct AIUsageCache: AIUsageCacheReading {
    let directory: URL
    init(directory: URL? = nil) {
        self.directory = directory ?? Self.sharedDirectory ?? FileManager.default.temporaryDirectory.appendingPathComponent("Maco-AIUsage-unavailable")
    }
    static var sharedDirectory: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "MacoBackgroundGroupIdentifier") as? String,
              let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return url.appendingPathComponent("AIUsage", isDirectory: true)
    }
    func loadRecords() throws -> [AIUsageKind: AIUsageRecord] {
        var records: [AIUsageKind: AIUsageRecord] = [:]
        for kind in AIUsageKind.allCases { records[kind] = try load(kind) }
        return records
    }
    func load(_ kind: AIUsageKind) throws -> AIUsageRecord? {
        let url = file(kind)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard url.resolvingSymlinksInPath().path == url.path,
              (try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? Int.max <= 256 * 1024 else { throw AIUsageError.invalidData }
        let data = try Data(contentsOf: url, options: .uncached)
        guard data.count <= 256 * 1024, let record = try? JSONDecoder().decode(AIUsageRecord.self, from: data),
              record.kind == kind, record.snapshot?.kind == kind || record.snapshot == nil,
              record.snapshot?.manual != true, (record.snapshot?.windows.count ?? 0) <= 24,
              (record.snapshot?.balances.count ?? 0) <= 8 else { throw AIUsageError.invalidData }
        return record
    }
    func file(_ kind: AIUsageKind) -> URL { directory.appendingPathComponent(kind.rawValue + ".json") }
    func lock(_ kind: AIUsageKind) throws -> AIUsageFileLock {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard directory.resolvingSymlinksInPath().path == directory.path else { throw AIUsageError.cacheWrite }
        return try AIUsageFileLock(url: directory.appendingPathComponent(kind.rawValue + ".lock"))
    }
    /// Caller holds the provider lock for both credential changes and the entire refresh transaction.
    func saveLocked(_ record: AIUsageRecord) throws {
        let url = file(record.kind)
        guard url.resolvingSymlinksInPath().path == url.path else { throw AIUsageError.cacheWrite }
        let data = try JSONEncoder().encode(record)
        guard data.count <= 256 * 1024 else { throw AIUsageError.invalidData }
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

final class AIUsageFileLock {
    private let fd: Int32
    init(url: URL) throws {
        fd = Darwin.open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AIUsageError.cacheWrite }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { Darwin.close(fd); throw AIUsageError.busy }
    }
    deinit { flock(fd, LOCK_UN); Darwin.close(fd) }
}
