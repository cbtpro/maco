import AppKit
import Foundation

@MainActor
final class CleanupCSVViewModel: ObservableObject {
    @Published private(set) var commands: [CleanupCommand] = []
    @Published private(set) var plans: [SpaceReclaimPlan] = []
    @Published private(set) var message: String?
    @Published var showingMessage = false
    private let repository: CleanupCSVRepository
    private(set) var loaded = false
    init(repository: CleanupCSVRepository = CleanupCSVRepository()) { self.repository = repository }
    var directory: URL { repository.directory }
    func load() {
        var notices: [String] = []
        do {
            let result = try repository.load("commands", decode: CleanupCSVCodec.commands)
            commands = result.value
            if let notice = result.notice { notices.append(notice) }
        } catch { notices.append("commands.csv: " + error.localizedDescription) }
        do {
            let result = try repository.load("plans", decode: CleanupCSVCodec.plans)
            plans = result.value
            if let notice = result.notice { notices.append(notice) }
        } catch { notices.append("plans.csv: " + error.localizedDescription) }
        loaded = true
        message = notices.isEmpty ? nil : notices.joined(separator: "\n\n")
        showingMessage = !notices.isEmpty
        OperationLog.shared.write(notices.isEmpty ? "cleanup.csv_loaded" : "cleanup.csv_notice", fields: ["commands": commands.count, "plans": plans.count])
    }
    func edit(_ name: String) { NSWorkspace.shared.open(repository.file(name)) }
    func reveal() { NSWorkspace.shared.open(repository.directory) }
    func notifyMissingCommand(_ id: String) {
        message = L10n.format("方案引用的命令 %@ 不存在，请检查 commands.csv 或修改 plans.csv 中的动作。", id)
        showingMessage = true
    }
}
