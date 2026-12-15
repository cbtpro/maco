import AppKit
import Foundation

@MainActor
final class SpaceReclaimViewModel: ObservableObject {
    @Published var category: SpaceReclaimCategory? { didSet { ensureSelection() } }
    @Published var query = "" { didSet { ensureSelection() } }
    @Published var selectedID: String? { didSet { feedback = nil; error = nil } }
    @Published private(set) var feedback: String?
    @Published private(set) var error: String?
    @Published private(set) var plans: [SpaceReclaimPlan]
    var commands: [CleanupCommand] = []
    private let openURL: (URL) -> Bool
    private let applicationURL: (String) -> URL?
    private let copyText: (String) -> Bool
    private let log: (String, [String: Any]) -> Void
    private let home: URL

    init(plans: [SpaceReclaimPlan]? = nil, home: URL = UserDirectories.home,
         openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) },
         applicationURL: @escaping (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
         copyText: @escaping (String) -> Bool = {
             NSPasteboard.general.clearContents()
             return NSPasteboard.general.setString($0, forType: .string)
         }, log: @escaping (String, [String: Any]) -> Void = { OperationLog.shared.write($0, fields: $1) }) {
        self.plans = plans ?? SpaceReclaimCatalog.plans()
        self.home = home; self.openURL = openURL; self.applicationURL = applicationURL
        self.copyText = copyText; self.log = log
        selectedID = self.plans.first?.id
    }
    var rows: [SpaceReclaimPlan] { plans.filter { (category == nil || $0.category == category) && $0.matches(query) } }
    var selected: SpaceReclaimPlan? { rows.first { $0.id == selectedID } }
    private func ensureSelection() { if selected == nil { selectedID = rows.first?.id } }

    func replacePlans(_ values: [SpaceReclaimPlan], commands: [CleanupCommand]) {
        plans = values; self.commands = commands
        ensureSelection()
    }
    func title(for action: SpaceReclaimAction) -> String {
        if case .route(.command(let id)) = action, let command = commands.first(where: { $0.id == id }) { return command.title }
        if case .folder(let path) = action { return L10n.tr("定位目录") + " · " + URL(fileURLWithPath: path).lastPathComponent }
        return action.title
    }

    func perform(_ action: SpaceReclaimAction, onRoute: (SpaceReclaimRoute) -> Void) {
        // Only actions on the currently visible plan may run; stale selections cannot open unrelated locations.
        guard let plan = selected, plan.actions.contains(action) else { return }
        feedback = nil; error = nil
        let success: Bool
        switch action {
        case .route(let route): onRoute(route); success = true
        case .inspect(let command):
            success = copyText(command)
            if success { feedback = L10n.tr("已复制检查命令，未执行。") }
        default:
            success = action.url(home: home, application: applicationURL).map(openURL) ?? false
            if success { feedback = L10n.tr("已打开管理入口，请按方案核对后操作。") }
        }
        if !success { error = L10n.tr("无法打开或复制。目录可能不存在、应用未安装或权限不足；可按方案手动进入。") }
        log(success ? "storage.plan_action" : "storage.plan_action_failed", ["planID": plan.id, "action": action.kind])
    }
}
