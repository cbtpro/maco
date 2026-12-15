import Foundation

enum ChromiumBrowser: String, Codable, CaseIterable {
    case chrome, edge, brave, arc, chromium, vivaldi
    var name: String {
        switch self { case .chrome: return "Chrome"; case .edge: return "Edge"; case .brave: return "Brave"; case .arc: return "Arc"; case .chromium: return "Chromium"; case .vivaldi: return "Vivaldi" }
    }
    var bundleIdentifier: String {
        switch self {
        case .chrome: return "com.google.Chrome"
        case .edge: return "com.microsoft.edgemac"
        case .brave: return "com.brave.Browser"
        case .arc: return "company.thebrowser.Browser"
        case .chromium: return "org.chromium.Chromium"
        case .vivaldi: return "com.vivaldi.Vivaldi"
        }
    }
    var relativeDirectory: String {
        switch self {
        case .chrome: return "Google/Chrome"
        case .edge: return "Microsoft Edge"
        case .brave: return "BraveSoftware/Brave-Browser"
        case .arc: return "Arc/User Data"
        case .chromium: return "Chromium"
        case .vivaldi: return "Vivaldi"
        }
    }
}
struct BrowserStorageProfile: Codable, Equatable, Identifiable {
    let browser: ChromiumBrowser
    let directory: String
    let running: Bool
    var id: String { browser.rawValue + ":" + directory }
}
struct OpenAIBrowserStorage: Codable, Equatable {
    let origin: String
    let entries: [String: String]
    func validate() throws {
        guard origin == "https://platform.openai.com", !entries.isEmpty, entries.count <= 512,
              entries.allSatisfy({ $0.key.utf8.count <= 64 * 1024 && $0.value.utf8.count <= 2 * 1024 * 1024 }),
              let size = try? JSONEncoder().encode(self).count, size <= 2 * 1024 * 1024 else { throw BrowserStorageError.invalidData }
    }
}
enum BrowserStorageError: String, Codable, LocalizedError {
    case unavailable, running, permission, changed, invalidData, tooLarge, empty, readerMissing, timeout, serviceUnavailable
    var errorDescription: String? {
        switch self {
        case .serviceUnavailable: return "浏览器导入辅助进程未连接，请重新打开 Maco 后重试。"
        case .unavailable: return "未找到所选浏览器资料，请重新检测。"
        case .running: return "请先正常退出所选浏览器，再重新检测并导入，以读取已保存的登录状态。"
        case .permission: return "无法访问浏览器本地存储，请检查目录权限或系统的完全磁盘访问设置。"
        case .changed: return "浏览器本地存储在读取期间发生变化，请退出浏览器后重试。"
        case .invalidData: return "浏览器本地存储格式无法识别，未导入任何数据。"
        case .tooLarge: return "浏览器本地存储超过本次安全读取上限，请使用 Maco 内的网页登录。"
        case .empty: return "所选资料没有 OpenAI Platform 本地存储，请先在该浏览器登录 API 平台。"
        case .readerMissing: return "浏览器存储读取组件缺失，请重新安装完整的 Maco。"
        case .timeout: return "读取浏览器本地存储超时，请退出浏览器后重试。"
        }
    }
}
