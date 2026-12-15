import Foundation

enum SpaceReclaimCategory: Int, CaseIterable, Identifiable {
    case files, development, applications, system
    var id: Self { self }
    var title: String {
        switch self {
        case .files: return L10n.tr("文件与媒体")
        case .development: return L10n.tr("开发环境与构建")
        case .applications: return L10n.tr("应用数据与备份")
        case .system: return L10n.tr("系统存储与诊断")
        }
    }
}

enum SpaceReclaimRoute: Equatable {
    case migration, caches, wallpapers, command(String)
}

/// An inspection or navigation action only. This catalog has no executable deletion actions.
enum SpaceReclaimAction: Equatable {
    case folder(String), application(String), storageSettings, inspect(String), route(SpaceReclaimRoute)
    var title: String {
        switch self {
        case .folder: return L10n.tr("定位目录")
        case .application: return L10n.tr("打开管理应用")
        case .storageSettings: return L10n.tr("打开系统存储")
        case .inspect: return L10n.tr("复制检查命令")
        case .route(.migration): return L10n.tr("查看迁移项目")
        case .route(.caches): return L10n.tr("清理缓存")
        case .route(.wallpapers): return L10n.tr("视频壁纸")
        case .route(.command): return L10n.tr("查看清理方法")
        }
    }
    var kind: String {
        switch self {
        case .folder: return "folder"
        case .application: return "application"
        case .storageSettings: return "settings"
        case .inspect: return "inspect"
        case .route: return "route"
        }
    }
    func url(home: URL, application: (String) -> URL?) -> URL? {
        switch self {
        case .folder(let path): return path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : home.appendingPathComponent(path, isDirectory: true)
        case .application(let bundle): return application(bundle)
        case .storageSettings: return URL(string: "x-apple.systempreferences:com.apple.settings.Storage")
        case .inspect, .route: return nil
        }
    }
}

struct SpaceReclaimPlan: Identifiable {
    let id: String
    let category: SpaceReclaimCategory
    let title: String
    let method: String
    let steps: String
    let caution: String
    let actions: [SpaceReclaimAction]
    let documentation: URL?
    let directories: String
    let programs: String
    func matches(_ query: String) -> Bool {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || [title, category.title, method, steps, caution, directories, programs].contains { $0.localizedStandardContains(value) }
    }
}

enum SpaceReclaimCatalog {
    static func plans() -> [SpaceReclaimPlan] {
        (try? CleanupCSVCodec.plans(CleanupCSVCodec.bundled("plans"))) ?? []
    }
}
