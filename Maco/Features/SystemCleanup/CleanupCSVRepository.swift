import Foundation

struct CleanupCSVLoad<Value> {
    let value: Value
    let notice: String?
}

/// User-owned, bounded configuration files. Recovery never overwrites an unreadable file or a failed backup.
final class CleanupCSVRepository {
    let directory: URL
    private let defaults: (String) throws -> Data
    private let backup: (Data, URL) throws -> Void
    private let maximumBytes = 2 * 1024 * 1024
    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Maco/SystemCleanup", isDirectory: true),
         defaults: @escaping (String) throws -> Data = CleanupCSVCodec.bundled,
         backup: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: .withoutOverwriting) }) {
        self.directory = directory; self.defaults = defaults; self.backup = backup
    }
    func file(_ name: String) -> URL { directory.appendingPathComponent(name + ".csv") }
    func load<Value>(_ name: String, decode: (Data) throws -> Value) throws -> CleanupCSVLoad<Value> {
        // Validate packaged defaults before any modification to user files.
        let defaultData = try defaults(name)
        let defaultValue = try decode(defaultData)
        try ensureDirectory(directory)
        let url = file(name)
        if !FileManager.default.fileExists(atPath: url.path) {
            // A dangling symlink still exists as a filesystem entry and must never be replaced.
            if (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil { throw CocoaError(.fileWriteNoPermission) }
            try defaultData.write(to: url, options: .withoutOverwriting)
            OperationLog.shared.write("cleanup.csv_initialized", fields: ["catalog": name])
            return .init(value: defaultValue, notice: nil)
        }
        let data = try read(url)
        do {
            if let updated = try CleanupCSVCodec.addingImpactColumns(data, defaults: defaultData, name: name) {
                let value = try decode(updated)
                let destination = try saveBackup(data, name: name, kind: "before-columns")
                guard try read(url) == data else {
                    throw NSError(domain: "Maco.CleanupCSV", code: 2, userInfo: [NSLocalizedDescriptionKey: L10n.tr("CSV 在读取期间已改变，已保留当前文件，请重新加载。")])
                }
                try updated.write(to: url, options: .atomic)
                OperationLog.shared.write("cleanup.csv_columns_added", fields: ["catalog": name, "backup": destination.lastPathComponent])
                return .init(value: value, notice: L10n.format("%@ 已补充目录与程序列，原有内容已保留。升级前备份：%@", url.lastPathComponent, "Backups/" + destination.lastPathComponent))
            }
            return .init(value: try decode(data), notice: nil)
        }
        catch let error as CSVFormatError {
            let destination: URL
            do { destination = try saveBackup(data, name: name, kind: "invalid") }
            catch let backupError {
                throw NSError(domain: "Maco.CleanupCSV", code: 1, userInfo: [NSLocalizedDescriptionKey: L10n.format("%@ 格式错误：%@。备份失败，原文件未覆盖：%@", url.lastPathComponent, error.localizedDescription, backupError.localizedDescription)])
            }
            guard try read(url) == data else {
                throw NSError(domain: "Maco.CleanupCSV", code: 2, userInfo: [NSLocalizedDescriptionKey: L10n.tr("CSV 在读取期间已改变，已保留当前文件，请重新加载。")])
            }
            try defaultData.write(to: url, options: .atomic)
            OperationLog.shared.write("cleanup.csv_recovered", fields: ["catalog": name, "line": error.line, "column": error.column, "backup": destination.lastPathComponent])
            return .init(value: defaultValue, notice: L10n.format("%@ 格式错误：%@\n已备份到 %@，并恢复默认 CSV。", url.lastPathComponent, error.localizedDescription, destination.path))
        }
    }
    private func saveBackup(_ data: Data, name: String, kind: String) throws -> URL {
        let backups = directory.appendingPathComponent("Backups", isDirectory: true)
        try ensureDirectory(backups)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let destination = backups.appendingPathComponent(name + "." + kind + "-" + stamp + "-" + UUID().uuidString + ".csv")
        try backup(data, destination)
        return destination
    }
    private func ensureDirectory(_ url: URL) throws {
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) {
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw CocoaError(.fileWriteNoPermission) }
        } else {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }
    private func read(_ url: URL) throws -> Data {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileReadNoPermission) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
        guard data.count <= maximumBytes else { throw NSError(domain: "Maco.CleanupCSV", code: 3, userInfo: [NSLocalizedDescriptionKey: L10n.tr("CSV 超过 2 MiB，未修改文件，请缩小后重试。")]) }
        return data
    }
}
