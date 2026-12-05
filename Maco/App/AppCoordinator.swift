import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
    case overview, monitoring, storage, cleanup, applications, developer
    case network, calendar, system, files, containers, automation, privacy, assistant

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: return "概览"
        case .monitoring: return "系统监控"
        case .storage: return "磁盘管理"
        case .cleanup: return "系统清理"
        case .applications: return "应用管理"
        case .developer: return "开发者工具"
        case .network: return "网络管理"
        case .calendar: return "日历"
        case .system: return "系统管理"
        case .files: return "文件管理"
        case .containers: return "容器管理"
        case .automation: return "自动化"
        case .privacy: return "隐私与安全"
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
