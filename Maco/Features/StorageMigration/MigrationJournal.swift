import Foundation

final class MigrationJournal {
    private static let lock = NSRecursiveLock()
    private let directory: URL
    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Maco/Migrations", isDirectory: true)) { self.directory = directory }

    func save(_ record: MigrationRecord) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(record.id.uuidString + ".json")
        try JSONEncoder().encode(record).write(to: url, options: .atomic)
        try MigrationDurability.synchronize(url)
        try MigrationDurability.synchronize(directory, directory: true)
        MigrationLog.shared.write("journal.saved", fields: ["id": record.id.uuidString, "phase": record.phase.rawValue,
            "source": record.source.path, "originalRemoved": record.originalRemoved, "message": record.message ?? ""])
        do {
            _ = try MigrationDirectoryMap.write(records: records(), target: record.request.targetRoot.url)
        } catch {
            // A missing/disconnected volume or index error must not break the durable recovery journal.
            MigrationLog.shared.write("directory_map.failed", fields: ["target": record.request.targetRoot.path, "message": error.localizedDescription])
        }

    }
    func archivedFailure(_ id: UUID) throws -> MigrationRecord? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let url = directory.appendingPathComponent("ArchivedFailures", isDirectory: true).appendingPathComponent(id.uuidString + ".json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let record = try JSONDecoder().decode(MigrationRecord.self, from: Data(contentsOf: url))
        guard record.id == id, record.phase == .rolledBack, !record.originalRemoved else {
            throw MigrationFailure("归档记录不是可重试的安全回滚任务。")
        }
        return record
    }

    /// Preserve failure diagnostics outside the active recovery list after residue recycling.
    func archiveFailure(_ record: MigrationRecord) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard record.phase == .rolledBack, !record.originalRemoved else { throw MigrationFailure("仅可归档已安全回滚的失败记录。") }
        let history = directory.appendingPathComponent("ArchivedFailures", isDirectory: true)
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        for suffix in [".json", ".paused"] {
            let source = directory.appendingPathComponent(record.id.uuidString + suffix)
            if FileManager.default.fileExists(atPath: source.path) {
                let target = history.appendingPathComponent(source.lastPathComponent)
                guard !FileManager.default.fileExists(atPath: target.path) else { throw MigrationFailure("失败记录归档已存在，原记录保留。") }
                try FileManager.default.moveItem(at: source, to: target)
            }
        }
        try MigrationDurability.synchronize(history, directory: true)
        try MigrationDurability.synchronize(directory, directory: true)
    }

    func setPaused(_ id: UUID, _ value: Bool) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(id.uuidString + ".paused")
        if value { try Data().write(to: url, options: .atomic); try MigrationDurability.synchronize(url) }
        else if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        try MigrationDurability.synchronize(directory, directory: true)
        MigrationLog.shared.write(value ? "checkpoint.paused" : "checkpoint.resumed", fields: ["id": id.uuidString])
    }
    func records() throws -> [MigrationRecord] {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.map {
                var record = try JSONDecoder().decode(MigrationRecord.self, from: Data(contentsOf: $0))
                record.isPaused = FileManager.default.fileExists(atPath: directory.appendingPathComponent(record.id.uuidString + ".paused").path)
                return record
            }
            .sorted { $0.createdAt > $1.createdAt }
    }
}

/// Human-readable index only. Recovery always uses the private journal, never this editable file.
enum MigrationDirectoryMap {
    struct Entry: Codable {
        let projectName: String
        let applicationName: String
        let originalDirectoryName: String
        let originalPath: String
        let uuidDirectory: String
        let dataDirectory: String
        let backupDirectory: String?
        let status: String
        let createdAt: Date
    }
    struct Document: Codable {
        let schemaVersion: Int
        let updatedAt: Date
        let directories: [String: Entry]
    }
    @discardableResult static func write(records: [MigrationRecord], target: URL) throws -> URL? {
        let manager = FileManager.default
        let root = target.appendingPathComponent("Maco-Migrations", isDirectory: true)
        var directory: ObjCBool = false
        guard manager.fileExists(atPath: root.path, isDirectory: &directory) else { return nil }
        guard directory.boolValue, root.resolvingSymlinksInPath().path == root.path else { throw MigrationFailure("迁移目录映射位置无效。") }
        var entries: [String: Entry] = [:]
        for record in records where record.request.targetRoot.path == target.path {
            guard manager.fileExists(atPath: record.transaction.path, isDirectory: &directory), directory.boolValue,
                  record.transaction.resolvingSymlinksInPath().path == record.transaction.path else { continue }
            entries[record.id.uuidString] = .init(
                projectName: record.request.profile == .generic ? record.request.application.name : L10n.tr(record.request.profile.titleKey),
                applicationName: record.request.application.name, originalDirectoryName: record.source.lastPathComponent,
                originalPath: record.source.path, uuidDirectory: record.transaction.path, dataDirectory: record.destination.path,
                backupDirectory: record.externalSDK == nil ? record.backup.path : nil, status: record.phase.rawValue, createdAt: record.createdAt)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let document = Document(schemaVersion: 1, updatedAt: Date(), directories: entries)
        let header = "// Maco UUID directory map: projectName = 项目名, originalPath = 原始目录.\n// 自动生成的说明索引；只包含仍存在的 UUID 目录，不含授权书签，不用于执行恢复。\n"
        var data = Data(header.utf8); data.append(try encoder.encode(document)); data.append(0x0A)
        let url = root.appendingPathComponent("directory-map.json5")
        guard url.resolvingSymlinksInPath().path == url.path else { throw MigrationFailure("迁移目录映射位置无效。") }
        try data.write(to: url, options: .atomic)
        return url
    }
}
