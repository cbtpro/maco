import Darwin
import Foundation

/// Shared by the signed discovery helper and the main app. Profiles never execute shell configuration.
enum MigrationProfile: String, Codable, CaseIterable, Identifiable {
    case generic, androidSDK, androidAVD, xcodeDerivedData, xcodeArchives, xcodeDeviceSupport, dockerDesktop
    case npmCache, nvmCache, nvmVersions, vscodeExtensions, huggingFaceCache, harmonySDK, xcodeData, vscodeData, androidData, androidUserData, userCache, developerData
    /// Only disposable caches have a delete-and-rebuild option; installed SDKs/models/versions never do.
    var rebuildableCachePaths: [String]? {
        switch self {
        case .npmCache: return ["_cacache", "_npx", "_prebuilds"]
        case .nvmCache, .xcodeDerivedData: return ["."]
        default: return nil
        }
    }
    var id: Self { self }
    var titleKey: String {
        switch self {
        case .userCache: return "用户缓存"
        case .huggingFaceCache: return "Hugging Face 缓存"
        case .npmCache: return "npm 缓存"
        case .nvmCache: return "nvm 下载缓存"
        case .nvmVersions: return "nvm Node 版本"
        case .vscodeData: return "VS Code 数据"
        case .vscodeExtensions: return "VS Code 扩展"
        case .generic: return "高级自定义迁移"
        case .androidData: return "Android 开发数据"
        case .androidSDK: return "Android SDK"
        case .harmonySDK: return "鸿蒙 SDK 与开发数据"
        case .androidUserData: return "Android 用户数据"
        case .androidAVD: return "Android 模拟器"
        case .xcodeDerivedData: return "Xcode 构建缓存"
        case .developerData: return "Apple 开发数据"
        case .xcodeData: return "Xcode 开发数据"
        case .xcodeArchives: return "Xcode 归档"
        case .xcodeDeviceSupport: return "Xcode 设备支持文件"
        case .dockerDesktop: return "Docker Desktop 磁盘映像"
        }
    }
    var bundleIdentifier: String? {
        switch self {
        case .userCache: return "com.chenbitao.maco.user-cache"
        case .huggingFaceCache: return "co.huggingface.cache"
        case .npmCache: return "org.npmjs.npm"
        case .nvmCache, .nvmVersions: return "io.nvm"
        case .vscodeData, .vscodeExtensions: return "com.microsoft.VSCode"
        case .generic: return nil
        case .androidData, .androidUserData, .androidSDK, .androidAVD: return "com.google.android.studio"
        case .harmonySDK: return "com.huawei.devecostudio.ds"
        case .developerData, .xcodeData, .xcodeDerivedData, .xcodeArchives, .xcodeDeviceSupport: return "com.apple.dt.Xcode"
        case .dockerDesktop: return "com.docker.docker"
        }
    }
    var detailKey: String {
        switch self {
        case .userCache: return "整体迁移 ~/.cache，包含 Hugging Face 及目录内其他应用缓存，保留原路径和符号链接；请先停止下载、训练、推理及使用这些缓存的应用和任务。迁移后重开应用，外置盘需保持连接。"
        case .huggingFaceCache: return "迁移 Hugging Face 模型、数据集及 Xet 缓存，保留原路径和快照链接；请先停止下载、训练、推理及相关 AI 工具。迁移后重开工具，外置盘需保持连接。"
        case .npmCache: return "迁移 npm 缓存及 npx 数据，保留原路径；开始前需停止 Node 和包管理任务。"
        case .nvmCache: return "迁移 nvm 下载与编译缓存，保留原路径；开始前需停止版本安装、下载和构建任务。"
        case .nvmVersions: return "迁移 nvm 已安装的 Node 版本及其全局包，保留 PATH 和版本别名；开始前需停止 Node 和版本管理任务。"
        case .vscodeData: return "整体迁移 ~/.vscode，包含扩展、CLI、agent-plugins 和目录内配置，保留原路径；开始前请退出 VS Code 并停止相关任务。"
        case .vscodeExtensions: return "迁移 VS Code 扩展，保留原路径；开始前会退出编辑器，并检查扩展及 Node 后台任务。"
        case .generic: return "为未适配应用手动指定数据目录。"
        case .androidData: return "整体迁移 ~/Library/Android，包含 SDK 及目录内开发数据，保留原路径；~/.android 用户数据仍单独管理。请先停止下载、构建和设备调试并退出 Android Studio。"
        case .androidSDK: return "迁移 SDK 工具及平台包，保留原路径，已有 ANDROID_HOME 与项目 SDK 路径可继续使用。"
        case .harmonySDK: return "迁移 Huawei 开发数据目录及独立安装的 OpenHarmony SDK，统一保留 SDK、镜像和原路径链接；开始前需停止下载、构建、设备调试及模拟器。DevEco Studio 应用包内置 SDK 不单独迁移。"
        case .androidUserData: return "整体迁移 ~/.android，包含 AVD、设备调试密钥及目录内配置，保留原路径；请先关闭模拟器、停止 ADB 和相关任务并退出 Android Studio。"
        case .androidAVD: return "迁移 AVD 虚拟设备数据，保留原路径；开始前需关闭模拟器及相关任务。"
        case .xcodeDerivedData: return "迁移 DerivedData，保留 Xcode 原有构建路径；开始前需结束构建任务。"
        case .developerData: return "整体迁移 ~/Library/Developer，包含 Xcode、CoreSimulator 及目录内其他开发数据，保留原路径和符号链接；请先关闭模拟器、结束构建和调试任务并退出 Xcode。已挂载卷不会作为普通文件复制。"
        case .xcodeData: return "整体迁移 Xcode 开发数据，包含构建缓存、归档、设备支持和用户配置，保留原路径；请先结束构建、调试任务并退出 Xcode。"
        case .xcodeArchives: return "迁移 Archives，保留归档及 dSYM；不处理模拟器或 Xcode 应用程序包。"
        case .xcodeDeviceSupport: return "迁移 iOS DeviceSupport；开始前请结束设备调试并退出 Xcode。"
        case .dockerDesktop: return "自动备份已停止的 Docker 磁盘映像，随后由 Docker 官方设置完成位置变更。"
        }
    }
    var isCommandLineTool: Bool { [.npmCache, .nvmCache, .nvmVersions, .huggingFaceCache, .userCache].contains(self) }
    var allowsMissingApplication: Bool { isCommandLineTool || [.generic, .androidUserData, .androidData, .androidSDK, .androidAVD, .harmonySDK].contains(self) }
    // nvm/SDK tools and Xcode DerivedData may link to host tools or external build caches.
    // Keep these links verbatim without traversing their targets. The original root stays addressable.
    var preservesToolLinks: Bool { [.nvmCache, .nvmVersions, .harmonySDK, .xcodeData, .xcodeDerivedData, .vscodeData, .androidData, .androidUserData, .userCache, .developerData].contains(self) }
    var isAppleDevelopment: Bool {
        [.developerData, .xcodeData, .xcodeDerivedData, .xcodeArchives, .xcodeDeviceSupport].contains(self)
    }
    var requiresApplicationValidation: Bool { isAppleDevelopment || self == .huggingFaceCache }
    var recommendedTransferMethod: MigrationTransferMethod { isAppleDevelopment ? .direct : .sevenZip }
    var validationMessageKey: String {
        isAppleDevelopment ? "文件迁移已验证，内置原件保留；请重新打开 Xcode，验证项目构建和模拟器后再确认清理。" : "文件迁移已验证，内置原件保留；请验证 AI 工具后再确认清理。"
    }
    var validationActionKey: String {
        isAppleDevelopment ? "Xcode 与模拟器验证通过，清理内置原件" : "AI 工具验证通过，清理内置原件"
    }
    var usesVendorMigration: Bool { self == .dockerDesktop }
}

struct MigrationDiscoveredApp: Codable, Equatable {
    let name: String
    let bundleIdentifier: String
    let path: String
}

struct MigrationCandidate: Codable, Identifiable, Equatable {
    enum State: String, Codable { case ready, linked, external, unavailable }
    let profile: MigrationProfile
    let application: MigrationDiscoveredApp
    let sourcePath: String
    let resolvedDataPath: String
    let state: State
    let estimatedBytes: Int64?
    let estimateIsPartial: Bool
    var authorizedParent: MigrationLocation? = nil
    var title: String { profile == .generic || authorizedParent != nil ? application.name : L10n.tr(profile.titleKey) }
    var id: String { profile.rawValue + ":" + sourcePath }
}

struct MigrationExternalDisk: Identifiable, Equatable {
    let id: String
    let name: String
    let path: String
    let available: Int64
    var fileSystem = "unknown"
    var supportsMigration: Bool { MigrationDiskFormat.isAllowed(fileSystem) }
    var formatTitle: String { MigrationDiskFormat.title(fileSystem) }
}

/// Migration policy, kept separate from general-purpose volume inspection.
enum MigrationDiskFormat {
    static func isAllowed(_ name: String) -> Bool { DiskFileSystem.isAppleNative(name) }
    static func title(_ name: String) -> String { DiskFileSystem.title(name) }
    static func name(at url: URL) throws -> String { try DiskFileSystem.name(at: url) }
}

enum MigrationCatalog {
    static func defaultSourceAllowed(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let accountHome = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) }
        let home = URL(fileURLWithPath: accountHome ?? NSHomeDirectory()).resolvingSymlinksInPath().path
        let protected = [home, home + "/Library", home + "/Library/Application Support", home + "/Documents", home + "/Desktop", home + "/Downloads", home + "/Pictures", home + "/Movies", home + "/Music"]
        let forbidden = ["/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/private", "/dev",
                         home + "/Library/Containers", home + "/Library/Group Containers", home + "/Library/Mobile Documents", home + "/Library/CloudStorage"]
        let systemMetadata = Set([".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems"])
        return path != "/" && path.hasPrefix(home + "/") && !protected.contains(path) &&
            !url.pathComponents.contains(where: { systemMetadata.contains($0) }) &&
            !forbidden.contains(where: { path == $0 || path.hasPrefix($0 + "/") })
    }


    static var home: URL { UserDirectories.home }

    static func sourcePaths(for profile: MigrationProfile, home: URL = home, environment: [String: String] = ProcessInfo.processInfo.environment) -> [URL] {
        let manager = FileManager.default
        let hints = shellMigrationHints(home: home).merging(environment, uniquingKeysWith: { _, active in active })
        func path(_ relative: String) -> URL { home.appendingPathComponent(relative).standardizedFileURL }
        func expand(_ input: String) -> URL? {
            var value = input.replacingOccurrences(of: "$(HOME)", with: home.path)
            let variables = try! NSRegularExpression(pattern: #"\$\{([A-Za-z_][A-Za-z_0-9]*)\}|\$([A-Za-z_][A-Za-z_0-9]*)"#)
            let text = value as NSString
            for match in variables.matches(in: value, range: NSRange(location: 0, length: text.length)).reversed() {
                let key = text.substring(with: match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1))
                guard let replacement = key == "HOME" ? home.path : hints[key], let range = Range(match.range, in: value) else { return nil }
                value.replaceSubrange(range, with: replacement)
            }
            let expanded = value.hasPrefix("~/") ? home.path + String(value.dropFirst()) : value
            guard expanded.hasPrefix("/"), !expanded.contains("\n"), !expanded.contains("\r"), !expanded.contains("\0"),
                  !expanded.contains("$"), !expanded.contains("`"), !expanded.contains(";") else { return nil }
            return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        }
        switch profile {
        case .generic: return []
        case .userCache:
            var roots = [path(".cache")]
            if let value = hints["XDG_CACHE_HOME"], let root = expand(value), !roots.contains(root) { roots.append(root) }
            return roots.filter { root in !roots.contains { root.path.hasPrefix($0.path + "/") } }
        case .huggingFaceCache:
            // Keep the conventional location discoverable even when one tool overrides its cache.
            // Only read path hints; never inspect tokens or execute configuration files.
            var roots = [path(".cache/huggingface")]
            if let value = hints["HF_HOME"], let root = expand(value) { roots.append(root) }
            else if let value = hints["XDG_CACHE_HOME"], let root = expand(value) { roots.append(root.appendingPathComponent("huggingface")) }
            for key in ["HF_HUB_CACHE", "HUGGINGFACE_HUB_CACHE", "HF_DATASETS_CACHE", "HF_ASSETS_CACHE", "HUGGINGFACE_ASSETS_CACHE", "HF_XET_CACHE", "TRANSFORMERS_CACHE"] {
                if let value = hints[key], let root = expand(value) { roots.append(root) }
            }
            // A child cache is covered by its parent transaction; never offer both separately.
            var seen = Set<String>()
            let unique = roots.filter { seen.insert($0.path).inserted }
            return unique.filter { root in !unique.contains { root.path.hasPrefix($0.path + "/") } }
        case .npmCache:
            if let value = hints["npm_config_cache"] ?? hints["NPM_CONFIG_CACHE"] { return expand(value).map { [$0] } ?? [] }
            let userConfig: URL
            if let value = hints["npm_config_userconfig"] ?? hints["NPM_CONFIG_USERCONFIG"] {
                guard let url = expand(value) else { return [] }
                userConfig = url
            } else { userConfig = path(".npmrc") }
            if let value = npmCacheHint(at: userConfig) { return expand(value).map { [$0] } ?? [] }
            return [path(".npm")]
        case .nvmCache, .nvmVersions:
            let root: URL
            if let value = hints["NVM_DIR"] {
                guard let url = expand(value) else { return [] }
                root = url
            } else if let value = hints["XDG_CONFIG_HOME"] {
                guard let url = expand(value) else { return [] }
                root = url.appendingPathComponent("nvm")
            } else { root = path(".nvm") }
            return [root.appendingPathComponent(profile == .nvmCache ? ".cache" : "versions")]
        case .vscodeData: return [path(".vscode")]
        case .vscodeExtensions:
            if let value = hints["VSCODE_EXTENSIONS"] { return expand(value).map { [$0] } ?? [] }
            return [path(".vscode/extensions")]
        case .androidData: return [path("Library/Android")]
        case .androidSDK:
            var values = [path("Library/Android/sdk")]
            for key in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
                if let value = hints[key], let url = expand(value), !values.contains(where: { $0.path == url.path }) { values.append(url) }
            }
            return values
        case .harmonySDK:
            // User-installed packages and system images are separate from the signed IDE.
            // Never offer an SDK embedded in an .app, even through an environment hint.
            var roots = [path("Library/Huawei"), path("Library/OpenHarmony/Sdk")]
            for key in ["HOS_SDK_HOME", "OHOS_SDK_HOME", "HARMONYOS_SDK_HOME"] {
                if let value = hints[key], let root = expand(value) { roots.append(root) }
            }
            var seen = Set<String>()
            let unique = roots.filter { root in
                let resolved = root.resolvingSymlinksInPath()
                return !root.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") }) &&
                    !resolved.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") }) &&
                    seen.insert(root.path).inserted
            }
            return unique.filter { root in !unique.contains { root.path.hasPrefix($0.path + "/") } }
        case .androidUserData:
            if let value = hints["ANDROID_USER_HOME"], let url = expand(value) { return [url] }
            return [path(".android")]
        case .androidAVD:
            if let value = hints["ANDROID_AVD_HOME"], let url = expand(value) { return [url] }
            if let value = hints["ANDROID_USER_HOME"], let url = expand(value) { return [url.appendingPathComponent("avd")] }
            return [path(".android/avd")]
        case .xcodeDerivedData, .xcodeArchives:
            let preferences = path("Library/Preferences/com.apple.dt.Xcode.plist")
            let values = readConfiguration(preferences).flatMap {
                try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
            } ?? [:]
            let key = profile == .xcodeDerivedData ? "IDECustomDerivedDataLocation" : "IDEArchivesPath"
            if let value = values[key] as? String, !value.isEmpty, let custom = expand(value) { return [custom] }
            return [path(profile == .xcodeDerivedData ? "Library/Developer/Xcode/DerivedData" : "Library/Developer/Xcode/Archives")]
        case .xcodeDeviceSupport: return [path("Library/Developer/Xcode/iOS DeviceSupport")]
        case .developerData: return [path("Library/Developer")]
        case .xcodeData: return [path("Library/Developer/Xcode")]
        case .dockerDesktop:
            // Read known path fields only. They are discovery hints, never fields we write back.
            for file in ["settings-store.json", "settings.json"] {
                let url = path("Library/Group Containers/group.com.docker/" + file)
                guard let data = readConfiguration(url), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                for key in ["dataFolder", "diskImageLocation"] {
                    if let value = object[key] as? String, !value.isEmpty, let folder = expand(value) {
                        let possibilities = [folder, folder.appendingPathComponent("vms/0/data"), folder.appendingPathComponent("data")]
                        return possibilities.filter { hasDockerImage($0) }
                    }
                }
            }
            let defaultPath = path("Library/Containers/com.docker.docker/Data/vms/0/data")
            return manager.fileExists(atPath: defaultPath.path) ? [defaultPath] : []
        }
    }

    static func hasDockerImage(_ url: URL) -> Bool {
        ["Docker.raw", "Docker.qcow2"].contains { (try? FileManager.default.attributesOfItem(atPath: url.appendingPathComponent($0).path)) != nil }
    }

    static func discover(applications: [MigrationDiscoveredApp], home: URL = home,
                         environment: [String: String] = ProcessInfo.processInfo.environment,
                         estimateBudget: TimeInterval = 0.3) -> [MigrationCandidate] {
        var result: [MigrationCandidate] = []
        for profile in MigrationProfile.allCases where profile != .generic {
            let app = profile.isCommandLineTool ? nil : applications.first { $0.bundleIdentifier == profile.bundleIdentifier }
            guard let selected = app ?? (profile.allowsMissingApplication ? MigrationDiscoveredApp(name: profile.titleKey, bundleIdentifier: profile.bundleIdentifier!, path: "") : nil) else { continue }
            let configured = sourcePaths(for: profile, home: home, environment: environment)
            // A project-level nvm entry includes aliases, scripts and caches, not only versions.
            let sources = profile == .nvmVersions ? configured.map { $0.deletingLastPathComponent() } : configured
            for source in sources {
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: source.path),
                      let kind = attributes[.type] as? FileAttributeType, kind == .typeDirectory || kind == .typeSymbolicLink else { continue }
                if profile == .dockerDesktop, !hasDockerImage(source) { continue }
                let dockerImage = profile == .dockerDesktop ? ["Docker.raw", "Docker.qcow2"].map { source.appendingPathComponent($0) }.first { (try? FileManager.default.attributesOfItem(atPath: $0.path)) != nil } : nil
                let linked = kind == .typeSymbolicLink || dockerImage.map { (try? FileManager.default.attributesOfItem(atPath: $0.path)[.type] as? FileAttributeType) == .typeSymbolicLink } == true
                let volume = try? (dockerImage ?? source).resolvingSymlinksInPath().resourceValues(forKeys: [.volumeIsInternalKey])
                let unavailable = linked && !FileManager.default.fileExists(atPath: (dockerImage ?? source).path)
                let state: MigrationCandidate.State = unavailable ? .unavailable : (volume?.volumeIsInternal == false ? .external : (linked ? .linked : .ready))
                // Location refresh must not wait for per-directory size enumeration.
                // The main app's capacity worker supplies full, independently refreshed sizes.
                let estimate: (Int64?, Bool) = linked ? (nil, false) :
                    (estimateBudget <= 0 ? (nil, true) : estimateSize(source, budget: estimateBudget))
                result.append(.init(profile: profile, application: selected, sourcePath: source.path, resolvedDataPath: (dockerImage ?? source).resolvingSymlinksInPath().path, state: state,
                                    estimatedBytes: estimate.0, estimateIsPartial: estimate.1))
            }
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0.id).inserted }.sorted { left, right in
            if (left.state == .ready) != (right.state == .ready) { return left.state == .ready }
            if left.estimatedBytes != right.estimatedBytes { return (left.estimatedBytes ?? 0) > (right.estimatedBytes ?? 0) }
            return left.id < right.id
        }
    }

    static func permits(_ profile: MigrationProfile, bundleIdentifier: String, source: URL, home: URL = home,
                        environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        guard profile != .generic, bundleIdentifier == profile.bundleIdentifier else { return false }
        let paths = sourcePaths(for: profile, home: home, environment: environment)
        return paths.contains { $0.standardizedFileURL.path == source.standardizedFileURL.path } ||
            (profile == .nvmVersions && paths.contains { $0.deletingLastPathComponent().standardizedFileURL.path == source.standardizedFileURL.path })
    }

    /// Extract only the cache path; registry credentials and other npm settings stay in the helper.
    private static func npmCacheHint(at url: URL) -> String? {
        guard let data = readConfiguration(url),
              let text = String(data: data, encoding: .utf8) else { return nil }
        let pattern = try! NSRegularExpression(pattern: #"^\s*cache\s*=\s*(?:"([^"\r\n]*)"|'([^'\r\n]*)'|([^;#\r\n]*))\s*(?:[;#].*)?$"#, options: [.anchorsMatchLines, .caseInsensitive])
        let input = text as NSString
        guard let match = pattern.matches(in: text, range: NSRange(location: 0, length: input.length)).last else { return nil }
        for index in 1...3 where match.range(at: index).location != NSNotFound {
            return input.substring(with: match.range(at: index)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    static func shellAndroidHints(home: URL) -> [String: String] {
        shellMigrationHints(home: home).filter { $0.key.hasPrefix("ANDROID_") }
    }

    /// Resolve only literal assignments and variable references. Never source/evaluate a shell file.
    static func shellMigrationHints(home: URL) -> [String: String] {
        let assignment = try! NSRegularExpression(pattern: #"^\s*(?:export\s+)?([A-Za-z_][A-Za-z_0-9]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s;#]+))\s*(?:#.*)?$"#)
        var values = ["HOME": home.path]
        for file in [".profile", ".bash_profile", ".bashrc", ".zprofile", ".zshrc"] {
            let url = home.appendingPathComponent(file)
            guard let data = readConfiguration(url), let text = String(data: data, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                let input = String(line) as NSString
                guard let match = assignment.firstMatch(in: input as String, range: NSRange(location: 0, length: input.length)) else { continue }
                let key = input.substring(with: match.range(at: 1))
                guard key != "HOME" else { continue }
                for index in 2...4 where match.range(at: index).location != NSNotFound {
                    values[key] = input.substring(with: match.range(at: index))
                }
            }
        }
        let variable = try! NSRegularExpression(pattern: #"\$\{([A-Za-z_][A-Za-z_0-9]*)\}|\$([A-Za-z_][A-Za-z_0-9]*)"#)
        func resolve(_ key: String, depth: Int) -> String? {
            guard depth < 8, var value = values[key], !value.contains("`"), !value.contains("$("), !value.contains(";"), !value.contains("\0") else { return nil }
            let input = value as NSString
            for match in variable.matches(in: value, range: NSRange(location: 0, length: input.length)).reversed() {
                let range = match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1)
                guard let replacement = resolve(input.substring(with: range), depth: depth + 1), let swiftRange = Range(match.range, in: value) else { return nil }
                value.replaceSubrange(swiftRange, with: replacement)
            }
            return value
        }
        return Dictionary(uniqueKeysWithValues: ["ANDROID_HOME", "ANDROID_SDK_ROOT", "ANDROID_AVD_HOME", "ANDROID_USER_HOME", "HOS_SDK_HOME", "OHOS_SDK_HOME", "HARMONYOS_SDK_HOME", "NVM_DIR", "XDG_CONFIG_HOME", "NPM_CONFIG_CACHE", "npm_config_cache", "NPM_CONFIG_USERCONFIG", "npm_config_userconfig", "VSCODE_EXTENSIONS", "HF_HOME", "XDG_CACHE_HOME", "HF_HUB_CACHE", "HUGGINGFACE_HUB_CACHE", "HF_DATASETS_CACHE", "HF_ASSETS_CACHE", "HUGGINGFACE_ASSETS_CACHE", "HF_XET_CACHE", "TRANSFORMERS_CACHE"].compactMap { key in
            resolve(key, depth: 0).map { (key, $0) }
        })
    }

    private static func readConfiguration(_ url: URL) -> Data? {
        configurationReader.read(url.path) { readRegularConfiguration(url) }
    }

    private static let configurationReader = MigrationConfigurationReader()

    private static func readRegularConfiguration(_ url: URL) -> Data? {
        let fd = open(url.resolvingSymlinksInPath().path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var status = stat()
        guard fstat(fd, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG, status.st_size < 1024 * 1024 else { close(fd); return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 1024 * 1024), data.count < 1024 * 1024 else { return nil }
        return data
    }

    private static func estimateSize(_ root: URL, budget: TimeInterval) -> (Int64?, Bool) {
        let deadline = Date().addingTimeInterval(budget)
        var failed = false
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey], errorHandler: { _, _ in failed = true; return false }) else { return (nil, true) }
        var bytes: Int64 = 0
        var entries = 0
        while let item = enumerator.nextObject() as? URL {
            if Date() > deadline { return (bytes, true) }
            guard entries < 500 else { return (bytes, true) }
            let size: Int64? = autoreleasepool {
                guard let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else { return nil }
                return values.isRegularFile == true && values.isSymbolicLink != true ? Int64(values.fileSize ?? 0) : 0
            }
            guard let size else { return (bytes, true) }
            bytes += size; entries += 1
        }
        return (bytes, failed)
    }
}

/// Compatibility name; bounded probing is shared with other disk features.
typealias MigrationConfigurationReader = BoundedFileProbe<Data>
