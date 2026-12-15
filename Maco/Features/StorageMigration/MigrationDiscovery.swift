import AppKit
import Foundation

@MainActor
protocol MigrationDiscovering {
    func scan() async throws -> [MigrationCandidate]
}

struct MigrationCustomItem: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let sourcePath: String
    let parent: MigrationLocation
    let replacesID: String?
    var bundleIdentifier: String { "com.chenbitao.maco.custom-directory." + id.uuidString }
}

/// User-maintained entries are separate from vendor discovery and migration history.
@MainActor
final class MigrationCustomItemStore {
    private let defaults: UserDefaults
    private let key = "migration_custom_items_v1"
    private let allowed: (URL) -> Bool
    let policies: MigrationProjectPolicyStore
    init(defaults: UserDefaults = .standard, allowed: @escaping (URL) -> Bool = MigrationCatalog.defaultSourceAllowed) {
        self.defaults = defaults; self.allowed = allowed
        self.policies = MigrationProjectPolicyStore(defaults: defaults, allowed: allowed)
    }
    func load() throws -> [MigrationCustomItem] {
        let policy = try policies.load()
        let local = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([MigrationCustomItem].self, from: $0) } ?? []
        return policy.customProjects.filter(\.enabled).map { item in
            let path = policies.expanded(item.path)
            let parent = local.first { $0.id == item.id && $0.sourcePath == path }?.parent
                ?? MigrationLocation(path: URL(fileURLWithPath: path).deletingLastPathComponent().path, bookmark: nil)
            return .init(id: item.id, name: item.name, sourcePath: path, parent: parent,
                         replacesID: item.replacesID.map(policies.expandedID))
        }
    }
    func validate(name: String, path: String) throws -> URL {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.count <= 120, !name.contains(where: { $0.isNewline || $0 == "\0" }),
              path.hasPrefix("/") || path.hasPrefix("~/"), !path.contains(where: { $0.isNewline || $0 == "\0" }) else {
            throw MigrationFailure("请填写项目名称和完整的数据目录。")
        }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        guard allowed(url), !url.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") }) else {
            throw MigrationFailure("不能迁移系统目录、用户主目录、容器目录或互相包含的路径。")
        }
        return url
    }
    func save(name: String, source: URL, parent: MigrationLocation, replacing candidate: MigrationCandidate?) throws {
        let source = try validate(name: name, path: source.path)
        guard source.deletingLastPathComponent().path == parent.path else { throw MigrationFailure("目录位置或授权已变化，请重新选择目录。") }
        var items = try load()
        let existing = candidate.flatMap { row in items.first { $0.sourcePath == row.sourcePath } }
        let id = existing?.id ?? UUID()
        let replacement = existing != nil ? existing?.replacesID : (candidate?.profile == .generic ? nil : candidate?.id)
        guard !items.contains(where: { $0.id != id && $0.sourcePath == source.path }) else {
            throw MigrationFailure("该数据目录已在项目列表中。")
        }
        items.removeAll { $0.id == id }
        items.append(.init(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), sourcePath: source.path,
            parent: parent, replacesID: replacement))
        // Portable rules never carry authorization. Local bookmarks stay device-local.
        try policies.saveProject(.init(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), path: policies.portable(source.path),
            replacesID: replacement.map(policies.portableID)))
        var local = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([MigrationCustomItem].self, from: $0) } ?? []
        local.removeAll { $0.id == id }
        local.append(items.last!)
        try defaults.set(JSONEncoder().encode(local), forKey: key)
    }
    func remove(_ candidate: MigrationCandidate) throws {
        let loaded = try load()
        if let item = loaded.first(where: { $0.sourcePath == candidate.sourcePath }) { try policies.removeProject(item.id) }
        let local = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([MigrationCustomItem].self, from: $0) } ?? []
        let items = local.filter { $0.sourcePath != candidate.sourcePath }
        try defaults.set(JSONEncoder().encode(items), forKey: key)
    }
    func merge(_ automatic: [MigrationCandidate], home: URL = MigrationCatalog.home,
               environment: [String: String] = ProcessInfo.processInfo.environment,
               access: (MigrationLocation) throws -> () -> Void = SecurityScopedMigrationAccess().access) throws -> [MigrationCandidate] {
        let policy = try policies.load()
        let items = try load()
        let overrides = Set(items.compactMap(\.replacesID))
        let hiddenRoots = automatic.filter { !policies.isEnabled($0.profile, in: policy) || overrides.contains($0.id) }.map(\.sourcePath)
        let custom = items.map { item -> MigrationCandidate in
            let source = URL(fileURLWithPath: item.sourcePath)
            // Editing nvm's source to its configured root still needs the nvm adapter:
            // nvm.sh/nvm-exec and previously migrated child caches are external links.
            let nvmRoot = MigrationCatalog.sourcePaths(for: .nvmVersions, home: home, environment: environment).contains { $0.deletingLastPathComponent().path == source.path }
            let profile: MigrationProfile = nvmRoot ? .nvmVersions : .generic
            var state: MigrationCandidate.State = .unavailable
            var resolved = item.sourcePath
            if let release = try? access(item.parent) {
                defer { release() }
                resolved = source.resolvingSymlinksInPath().path
                var directory: ObjCBool = false
                if FileManager.default.fileExists(atPath: source.path, isDirectory: &directory), directory.boolValue {
                    let volume = try? source.resolvingSymlinksInPath().resourceValues(forKeys: [.volumeIsInternalKey])
                    state = volume?.volumeIsInternal == false ? .external : (resolved != source.path ? .linked : .ready)
                }
            }
            return .init(profile: profile, application: .init(name: item.name, bundleIdentifier: profile.bundleIdentifier ?? item.bundleIdentifier, path: ""),
                sourcePath: item.sourcePath, resolvedDataPath: resolved, state: state, estimatedBytes: nil,
                estimateIsPartial: true, authorizedParent: item.parent)
        }
        let customPaths = Set(custom.map(\.sourcePath))
        return automatic.filter { row in
            policies.isEnabled(row.profile, in: policy) && !overrides.contains(row.id) && !customPaths.contains(row.sourcePath) &&
                !hiddenRoots.contains { row.sourcePath == $0 || row.sourcePath.hasPrefix($0 + "/") }
        } + custom
    }
}

struct MigrationDiskDiscovery {
    func disks() -> [MigrationExternalDisk] {
        LocalVolumeInspector().mountedDisks(localOnly: true).compactMap { disk in
            let volume = disk.volume
            guard !volume.isInternal, volume.isLocal, !volume.isReadOnly, volume.supportsLinks,
                  MigrationDiskFormat.isAllowed(volume.fileSystem) else { return nil }
            return MigrationExternalDisk(id: volume.id, name: disk.name, path: disk.url.path,
                                         available: volume.available, fileSystem: volume.fileSystem)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

@MainActor
final class MigrationAuthorizationStore {
    private let defaults: UserDefaults
    private let key = "migration_authorized_directories"
    private let resolve: ((URL) throws -> MigrationLocation)?
    private let access: (MigrationLocation) throws -> () -> Void
    private let makeLocation: (URL) throws -> MigrationLocation
    init(defaults: UserDefaults = .standard, resolve: ((URL) throws -> MigrationLocation)? = nil,
         access: @escaping (MigrationLocation) throws -> () -> Void = { try SecurityScopedMigrationAccess().access($0) },
         makeLocation: @escaping (URL) throws -> MigrationLocation = { try SecurityScopedMigrationAccess.location($0) }) {
        self.defaults = defaults; self.resolve = resolve; self.access = access; self.makeLocation = makeLocation
    }
    private var locations: [String: MigrationLocation] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: MigrationLocation].self, from: $0) } ?? [:]
    }
    private func save(_ location: MigrationLocation) throws {
        var values = locations; values[location.path] = location
        defaults.set(try JSONEncoder().encode(values), forKey: key)
    }
    static func covers(_ root: String, path: String) -> Bool {
        root == path || root == "/" || path.hasPrefix(root + "/")
    }
    static func volumeRoot(for url: URL) -> URL {
        let parts = url.standardizedFileURL.pathComponents
        if parts.count >= 3, parts[1] == "Volumes" {
            return URL(fileURLWithPath: "/Volumes/" + parts[2], isDirectory: true)
        }
        return URL(fileURLWithPath: "/", isDirectory: true)
    }
    func existing(_ url: URL) -> MigrationLocation? {
        let expected = url.standardizedFileURL
        let candidates = locations.values.filter { Self.covers($0.path, path: expected.path) }
            .sorted { $0.path.count > $1.path.count }
        for location in candidates {
            guard let release = try? access(location) else { continue }
            defer { release() }
            if location.path == expected.path { return location }
            // Derive an exact child bookmark while its saved ancestor scope is open.
            // Worker path checks remain exact and do not accept arbitrary root bookmarks.
            guard let derived = try? makeLocation(expected), derived.path == expected.path,
                  (try? save(derived)) != nil else { continue }
            MigrationLog.shared.write("authorization.inherited", fields: ["path": expected.path, "root": location.path])
            return derived
        }
        return nil
    }
    func authorize(_ expected: URL) throws -> MigrationLocation {
        if let resolve { return try resolve(expected) }
        let expected = expected.resolvingSymlinksInPath()
        if let location = existing(expected) {
            MigrationLog.shared.write("authorization.reused", fields: ["path": expected.path]); return location
        }
        _ = try authorizeVolumeRoot(Self.volumeRoot(for: expected))
        guard let location = existing(expected) else { throw MigrationFailure("无法从磁盘授权创建目录访问权限，请重新授权磁盘。") }
        return location
    }
    @discardableResult func authorizeVolumeRoot(_ root: URL) throws -> MigrationLocation {
        let root = root.standardizedFileURL
        guard Self.volumeRoot(for: root).path == root.path else { throw MigrationFailure("请选择磁盘根目录进行授权。") }
        if let location = existing(root) { return location }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.directoryURL = root
        panel.prompt = L10n.tr("授权磁盘")
        panel.message = L10n.tr("允许 Maco 持久访问此磁盘及其子目录，用于迁移和恢复，避免逐个目录授权。系统隐私与受保护目录限制仍然生效。") + "\n" + root.path
        guard panel.runModal() == .OK, let selected = panel.url else { throw CancellationError() }
        guard selected.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path else {
            throw MigrationFailure("请选择磁盘根目录进行授权。")
        }
        let active = selected.startAccessingSecurityScopedResource()
        defer { if active { selected.stopAccessingSecurityScopedResource() } }
        let location = try makeLocation(selected)
        try save(location)
        MigrationLog.shared.write("authorization.volume_granted", fields: ["path": location.path])
        return location
    }
}


/// Rewrites only SDK variable assignments, preserving unrelated shell configuration.
enum AndroidSDKRestoreConfiguration {
    static func rewritten(_ text: String, destination: URL) -> String {
        let pattern = #"^(\s*(?:export\s+)?)(ANDROID_HOME|ANDROID_SDK_ROOT|ADB_HOME)\s*=.*$"#
        let regex = try! NSRegularExpression(pattern: pattern, options: .anchorsMatchLines)
        var value = text
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: value), let prefix = Range(match.range(at: 1), in: text), let key = Range(match.range(at: 2), in: text) else { continue }
            let name = String(text[key])
            let target = name == "ADB_HOME" ? destination.appendingPathComponent("platform-tools").path : destination.path
            value.replaceSubrange(range, with: String(text[prefix]) + name + "=" + ShellArgument.quote(target))
        }
        return value
    }
    static func update(home: URL, source: URL, destination: URL, backup: URL) throws {
        let manager = FileManager.default
        var changes: [(URL, Data, Data)] = []
        for name in [".zshrc", ".zprofile", ".bashrc", ".bash_profile"] {
            let path = home.appendingPathComponent(name)
            guard manager.fileExists(atPath: path.path) else { continue }
            guard path.resolvingSymlinksInPath().path == path.path else { throw MigrationFailure("终端配置是符号链接，请手动核对 SDK 路径。") }
            let data = try Data(contentsOf: path)
            guard data.count <= 4 * 1024 * 1024, let text = String(data: data, encoding: .utf8) else { throw MigrationFailure("无法读取终端 SDK 配置。") }
            let updated = Data(rewritten(text, destination: destination).utf8)
            if data != updated { changes.append((path, data, updated)) }
        }
        guard !changes.isEmpty else { return }
        guard backup.resolvingSymlinksInPath().path == backup.path else { throw MigrationFailure("SDK 配置备份位置发生变化。") }
        try manager.createDirectory(at: backup, withIntermediateDirectories: true)
        var written: [(URL, Data)] = []
        do {
            for (path, before, after) in changes {
                guard try Data(contentsOf: path) == before else { throw MigrationFailure("终端配置已变化，请重新检查。") }
                let saved = backup.appendingPathComponent(path.lastPathComponent)
                if !manager.fileExists(atPath: saved.path) { try before.write(to: saved, options: .withoutOverwriting) }
                let mode = try manager.attributesOfItem(atPath: path.path)[.posixPermissions]
                try after.write(to: path, options: .atomic)
                written.append((path, before))
                if let mode { try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: path.path) }
                MigrationLog.shared.write("sdk.configuration_updated", fields: ["file": path.lastPathComponent])
            }
        } catch {
            for (path, before) in written.reversed() { try? before.write(to: path, options: .atomic) }
            throw error
        }
    }
}

enum MigrationCandidateGrouping {
    static func projects(_ candidates: [MigrationCandidate], records: [MigrationRecord]) -> [MigrationCandidate] {
        candidates.filter { child in
            let preservedSDK = child.profile == .androidSDK && child.state == .external && records.contains { record in
                record.phase == .restored && record.externalSDK?.path == child.sourcePath &&
                    candidates.contains { $0.sourcePath == record.source.path && $0.state == .ready }
            }
            return !preservedSDK && !candidates.contains { parent in
                parent.state != .unavailable && child.sourcePath.hasPrefix(parent.sourcePath + "/")
            }
        }
    }
}
