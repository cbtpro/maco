import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
    case overview, monitoring, storage, migrationTasks, cleanup, applications, developer
    case network, calendar, gantt, system, files, containers, automation, privacy, assistant, logs

    var id: Self { self }

    var workspaceTitle: String {
        switch self {
        case .applications: return L10n.tr("应用与开发")
        case .calendar: return L10n.tr("日历与计划")
        case .network: return L10n.tr("网络与连接")
        default: return title
        }
    }

    func matches(_ query: String) -> Bool {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || [rawValue, title, workspaceTitle].contains { $0.localizedCaseInsensitiveContains(value) }
    }

    var title: String {
        switch self {
        case .overview: return L10n.tr("概览")
        case .monitoring: return L10n.tr("系统监控")
        case .storage: return L10n.tr("磁盘管理")
        case .migrationTasks: return L10n.tr("后台迁移任务")
        case .cleanup: return L10n.tr("系统清理")
        case .applications: return L10n.tr("应用管理")
        case .developer: return L10n.tr("开发者工具")
        case .network: return L10n.tr("网络管理")
        case .calendar: return L10n.tr("日历")
        case .gantt: return L10n.tr("任务甘特图")
        case .system: return L10n.tr("系统管理")
        case .files: return L10n.tr("文件管理")
        case .containers: return L10n.tr("容器管理")
        case .automation: return L10n.tr("自动化")
        case .privacy: return L10n.tr("隐私与安全")
        case .logs: return L10n.tr("操作日志")
        case .assistant: return "Maco AI"
        }
    }

    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .monitoring: return "waveform.path.ecg"
        case .storage: return "internaldrive"
        case .migrationTasks: return "arrow.triangle.2.circlepath.circle"
        case .cleanup: return "sparkles"
        case .applications: return "app"
        case .developer: return "hammer"
        case .network: return "network"
        case .calendar: return "calendar"
        case .gantt: return "chart.bar.xaxis"
        case .system: return "gearshape"
        case .files: return "folder"
        case .containers: return "shippingbox"
        case .automation: return "clock.arrow.circlepath"
        case .privacy: return "lock.shield"
        case .logs: return "list.bullet.rectangle"
        case .assistant: return "bubble.left.and.text.bubble.right"
        }
    }
}

@MainActor
final class AppCoordinator: ObservableObject {
    @Published var selection: AppSection? = .overview
}

struct MacoNavigationGroup: Identifiable {
    let title: String
    let sections: [AppSection]
    var id: String { title }
    static let sidebar: [Self] = [
        .init(title: "工作台", sections: [.overview, .monitoring, .storage, .cleanup, .migrationTasks]),
        .init(title: "工作空间", sections: [.calendar, .gantt, .containers, .automation]),
        .init(title: "更多工具", sections: [.network, .applications])
    ]
}
