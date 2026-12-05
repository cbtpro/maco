import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
    case overview, monitoring, storage, cleanup, applications, developer
    case network, calendar, gantt, system, files, containers, automation, privacy, assistant

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: return L10n.tr("概览")
        case .monitoring: return L10n.tr("系统监控")
        case .storage: return L10n.tr("磁盘管理")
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
        case .assistant: return "Maco AI"
        }
    }

    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .monitoring: return "waveform.path.ecg"
        case .storage: return "internaldrive"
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
        case .assistant: return "bubble.left.and.text.bubble.right"
        }
    }
}

@MainActor
final class AppCoordinator: ObservableObject {
    @Published var selection: AppSection? = .overview
}
