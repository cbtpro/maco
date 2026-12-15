import Foundation

/// Portable configuration only. Executable adapters and their safety boundaries stay in signed code.
struct MigrationProjectPolicy: Codable, Equatable {
    static let schemaVersion = 2
    static let catalogRevision = 20261209
    var schemaVersion = Self.schemaVersion
    var catalogRevision = Self.catalogRevision
    var builtinOverrides: [String: Bool] = [:]
    var customProjects: [Project] = []

    struct Project: Codable, Identifiable, Equatable {
        var id: UUID
        var name: String
        var path: String
        var enabled: Bool = true
        var replacesID: String?
    }
}

struct MigrationPolicyImport {
    let policy: MigrationProjectPolicy
    let changes: [String]
    let previous: MigrationProjectPolicy
}

@MainActor
final class MigrationProjectPolicyStore {
    static let key = "migration_project_policy_v2"
    static let backupKey = "migration_project_policy_previous"
    private let defaults: UserDefaults
    private let home: URL
    private let allowed: (URL) -> Bool
    init(defaults: UserDefaults = .standard, home: URL = MigrationCatalog.home,
         allowed: @escaping (URL) -> Bool = MigrationCatalog.defaultSourceAllowed) {
        self.defaults = defaults; self.home = home; self.allowed = allowed
    }

    static var profiles: [MigrationProfile] { MigrationProfile.allCases.filter { $0 != .generic } }
    func load() throws -> MigrationProjectPolicy {
        if let data = defaults.data(forKey: Self.key) {
            var policy = try decode(data)
            if policy.catalogRevision != MigrationProjectPolicy.catalogRevision || policy.schemaVersion != Self.schemaVersion(in: data) {
                policy = upgraded(policy)
                policy.catalogRevision = MigrationProjectPolicy.catalogRevision
                try persist(policy)
            }
            return policy
        }
        var policy = MigrationProjectPolicy()
        if let legacy = defaults.data(forKey: "migration_custom_items_v1") {
            let items = try JSONDecoder().decode([MigrationCustomItem].self, from: legacy)
            policy.customProjects = items.map { .init(id: $0.id, name: $0.name, path: portable($0.sourcePath),
                replacesID: $0.replacesID.flatMap { $0.hasPrefix("generic:") ? nil : portableID($0) }) }
            try validate(policy)
        }
        try persist(policy)
        MigrationLog.shared.write("policy.initialized", fields: ["schema": policy.schemaVersion, "projects": policy.customProjects.count])
        return policy
    }

    func exportData() throws -> Data {
        var portable = try load()
        for profile in Self.profiles { portable.builtinOverrides[profile.rawValue] = isEnabled(profile, in: portable) }
        return try encode(portable)
    }
    private static func schemaVersion(in data: Data) -> Int {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["schemaVersion"] as? Int ?? 0
    }
    func isEnabled(_ profile: MigrationProfile, in policy: MigrationProjectPolicy) -> Bool {
        policy.builtinOverrides[profile.rawValue] ?? true
    }
    func setEnabled(_ id: String, enabled: Bool) throws {
        var policy = try load()
        if Self.profiles.contains(where: { $0.rawValue == id }) { policy.builtinOverrides[id] = enabled }
        else if let index = policy.customProjects.firstIndex(where: { $0.id.uuidString == id }) { policy.customProjects[index].enabled = enabled }
        else { throw MigrationFailure("项目策略标识无效。") }
        try persist(policy)
    }
    func saveProject(_ project: MigrationProjectPolicy.Project) throws {
        var policy = try load()
        policy.customProjects.removeAll { $0.id == project.id }
        policy.customProjects.append(project)
        try persist(policy)
    }
    func removeProject(_ id: UUID) throws {
        var policy = try load(); policy.customProjects.removeAll { $0.id == id }; try persist(policy)
    }

    /// Merge by stable ID. Missing entries do not delete local customizations or future built-ins.
    func preview(_ data: Data) throws -> MigrationPolicyImport {
        let incoming = try decode(data)
        let previous = try load()
        var merged = previous
        for (id, enabled) in incoming.builtinOverrides { merged.builtinOverrides[id] = enabled }
        for item in incoming.customProjects {
            if let index = merged.customProjects.firstIndex(where: { $0.id == item.id }) { merged.customProjects[index] = item }
            else { merged.customProjects.append(item) }
        }
        merged.catalogRevision = MigrationProjectPolicy.catalogRevision
        try validate(merged)
        var changes = [String]()
        for id in incoming.builtinOverrides.keys.sorted() where isEnabled(MigrationProfile(rawValue: id)!, in: previous) != isEnabled(MigrationProfile(rawValue: id)!, in: merged) {
            let profile = MigrationProfile(rawValue: id)!
            changes.append(L10n.tr(profile.titleKey) + " · " + L10n.tr(merged.builtinOverrides[id] == true ? "启用" : "停用"))
        }
        for item in incoming.customProjects where previous.customProjects.first(where: { $0.id == item.id }) != item {
            changes.append(item.name + " · " + item.path + " · " + L10n.tr(item.enabled ? "启用" : "停用"))
        }
        return .init(policy: merged, changes: changes, previous: previous)
    }
    func apply(_ preview: MigrationPolicyImport) throws {
        guard try load() == preview.previous else { throw MigrationFailure("项目策略已变化，请重新导入并检视。") }
        try persist(preview.policy)
        MigrationLog.shared.write("policy.imported", fields: ["changes": preview.changes.count, "schema": preview.policy.schemaVersion])
    }
    func restorePrevious() throws {
        guard let data = defaults.data(forKey: Self.backupKey) else { throw MigrationFailure("没有可恢复的策略备份。") }
        let previous = try decode(data)
        try persist(previous)
        MigrationLog.shared.write("policy.restored")
    }
    func expanded(_ path: String) -> String {
        path == "~" ? home.path : (path.hasPrefix("~/") ? home.path + String(path.dropFirst()) : path)
    }
    func portable(_ path: String) -> String {
        path.hasPrefix(home.path + "/") ? "~" + String(path.dropFirst(home.path.count)) : path
    }
    func expandedID(_ id: String) -> String {
        guard let split = id.firstIndex(of: ":") else { return id }
        return String(id[...split]) + expanded(String(id[id.index(after: split)...]))
    }
    func portableID(_ id: String) -> String {
        guard let split = id.firstIndex(of: ":") else { return id }
        let profile = String(id[..<split]), path = portable(String(id[id.index(after: split)...]))
        // Keep edited legacy projects visible after built-ins were promoted to parent roots.
        let parents: [String: (String, String, String)] = [
            "vscodeExtensions": ("~/.vscode/extensions", "vscodeData", "~/.vscode"),
            "androidSDK": ("~/Library/Android/sdk", "androidData", "~/Library/Android"),
            "androidAVD": ("~/.android/avd", "androidUserData", "~/.android"),
            "huggingFaceCache": ("~/.cache/huggingface", "userCache", "~/.cache"),
            "xcodeData": ("~/Library/Developer/Xcode", "developerData", "~/Library/Developer"),
            "xcodeDerivedData": ("~/Library/Developer/Xcode/DerivedData", "developerData", "~/Library/Developer"),
            "xcodeArchives": ("~/Library/Developer/Xcode/Archives", "developerData", "~/Library/Developer"),
            "xcodeDeviceSupport": ("~/Library/Developer/Xcode/iOS DeviceSupport", "developerData", "~/Library/Developer")]
        if let value = parents[profile], path == value.0 { return value.1 + ":" + value.2 }
        return profile + ":" + path
    }
    private func encode(_ policy: MigrationProjectPolicy) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(policy)
    }
    private func decode(_ data: Data) throws -> MigrationProjectPolicy {
        guard data.count <= 4 * 1024 * 1024 else { throw MigrationFailure("项目策略文件过大（最大 4 MB）。") }
        struct Header: Decodable { let schemaVersion: Int }
        let version: Int
        do { version = try JSONDecoder().decode(Header.self, from: data).schemaVersion }
        catch { throw MigrationFailure("项目策略格式错误，请检查 JSON 和 schemaVersion。") }
        guard (1...MigrationProjectPolicy.schemaVersion).contains(version) else { throw MigrationFailure("此策略版本暂不支持，请升级 Maco 后重试。") }
        var policy: MigrationProjectPolicy
        do {
            if version == 1 {
                struct Legacy: Decodable {
                    struct Item: Decodable { let id: UUID; let name: String; let sourcePath: String; let replacesID: String? }
                    let builtinOverrides: [String: Bool]?
                    let customItems: [Item]
                }
                let legacy = try JSONDecoder().decode(Legacy.self, from: data)
                policy = .init(builtinOverrides: legacy.builtinOverrides ?? [:], customProjects: legacy.customItems.map {
                    .init(id: $0.id, name: $0.name, path: portable($0.sourcePath), replacesID: $0.replacesID.flatMap { $0.hasPrefix("generic:") ? nil : portableID($0) })
                })
            } else { policy = try JSONDecoder().decode(MigrationProjectPolicy.self, from: data) }
        } catch { throw MigrationFailure("项目策略格式错误，请检查字段类型、项目标识和路径。") }
        if version == 1 || policy.catalogRevision < MigrationProjectPolicy.catalogRevision { policy = upgraded(policy) }
        try validate(policy)
        return policy
    }
    private func upgraded(_ value: MigrationProjectPolicy) -> MigrationProjectPolicy {
        var policy = value
        let aliases = ["xcodeData": "developerData", "androidSDK": "androidData", "androidAVD": "androidUserData", "huggingFaceCache": "userCache", "vscodeExtensions": "vscodeData"]
        for (old, new) in aliases where policy.builtinOverrides[new] == nil {
            if let enabled = policy.builtinOverrides[old] { policy.builtinOverrides[new] = enabled }
        }
        for index in policy.customProjects.indices {
            policy.customProjects[index].replacesID = policy.customProjects[index].replacesID.map(portableID)
        }
        policy.schemaVersion = MigrationProjectPolicy.schemaVersion
        return policy
    }
    private func validate(_ policy: MigrationProjectPolicy) throws {
        guard policy.customProjects.count <= 1000, policy.builtinOverrides.keys.allSatisfy({ key in Self.profiles.contains { $0.rawValue == key } }),
              Set(policy.customProjects.map(\.id)).count == policy.customProjects.count else { throw MigrationFailure("项目策略包含未知适配器、重复标识或过多项目。") }
        var paths = Set<String>()
        for project in policy.customProjects {
            let path = expanded(project.path), url = URL(fileURLWithPath: path).standardizedFileURL
            guard project.path.hasPrefix("~/") || project.path.hasPrefix("/"), path == url.path, path.utf8.count <= 4096,
                  !path.contains(where: { $0.isNewline || $0 == "\0" }),
                  !project.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, project.name.count <= 120,
                  !project.name.contains(where: { $0.isNewline || $0 == "\0" }), allowed(url),
                  !url.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") }), paths.insert(path).inserted else {
                throw MigrationFailure("项目策略目录或名称无效，或同一目录被重复配置。")
            }
            if let id = project.replacesID {
                guard let split = id.firstIndex(of: ":"), Self.profiles.contains(where: { $0.rawValue == String(id[..<split]) }),
                      String(id[id.index(after: split)...]).hasPrefix("~/") || String(id[id.index(after: split)...]).hasPrefix("/") else {
                    throw MigrationFailure("项目策略的替换标识无效。")
                }
            }
        }
    }
    private func persist(_ policy: MigrationProjectPolicy) throws {
        try validate(policy)
        let data = try encode(policy)
        if let previous = defaults.data(forKey: Self.key), previous != data { defaults.set(previous, forKey: Self.backupKey) }
        defaults.set(data, forKey: Self.key)
        MigrationLog.shared.write("policy.saved", fields: ["schema": policy.schemaVersion, "catalogRevision": policy.catalogRevision, "customProjects": policy.customProjects.count])
    }
}
