import AppKit
import Foundation

enum CleanupCommandCategory: Int, CaseIterable, Identifiable {
    case packages, builds, tools, systemResources, containers, applications
    var id: Self { self }
    var title: String {
        switch self {
        case .packages: return L10n.tr("包管理缓存")
        case .builds: return L10n.tr("构建产物")
        case .tools: return L10n.tr("工具维护")
        case .systemResources: return L10n.tr("系统资源")
        case .containers: return L10n.tr("容器与虚拟机")
        case .applications: return L10n.tr("应用内与手动管理")
        }
    }
}

struct CleanupCommand: Identifiable, Equatable {
    let id: String
    let title: String
    let category: CleanupCommandCategory
    let scope: String
    let command: String
    let effect: String
    let caution: String
    let documentation: URL?
    let directories: String
    let programs: String

    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || [title, category.title, scope, command, effect, caution, directories, programs].contains { $0.localizedStandardContains(query) }
    }
}

/// A command reference, not a command runner. Nothing is executed while loading or copying rows.
@MainActor
final class CleanupCommandViewModel: ObservableObject {
    @Published var query = "" { didSet { selectVisibleRowIfNeeded() } }
    @Published var category: CleanupCommandCategory? { didSet { selectVisibleRowIfNeeded() } }
    @Published var selectedID: String? = "npm"
    @Published private(set) var copiedID: String?
    @Published private(set) var commands: [CleanupCommand]
    private var resetCopyTask: Task<Void, Never>?

    init(commands: [CleanupCommand]? = nil) { self.commands = commands ?? Self.catalog() }
    var rows: [CleanupCommand] { commands.filter { (category == nil || $0.category == category) && $0.matches(query) }.sorted { $0.category.rawValue < $1.category.rawValue } }
    var selected: CleanupCommand? { rows.first { $0.id == selectedID } }

    private func selectVisibleRowIfNeeded() {
        if selected == nil { selectedID = rows.first?.id }
    }

    func showCommand(_ id: String) {
        guard let row = commands.first(where: { $0.id == id }) else { return }
        category = nil
        query = row.title
        selectedID = row.id
    }

    func copy(_ id: String) {
        guard let row = commands.first(where: { $0.id == id }) else { return }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(row.command, forType: .string) else { return }
        copiedID = id
        MigrationLog.shared.write("cleanup.command_copied", fields: ["commandID": row.id])
        resetCopyTask?.cancel()
        resetCopyTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            self?.copiedID = nil
        }
    }

    static func catalog() -> [CleanupCommand] {
        (try? CleanupCSVCodec.commands(CleanupCSVCodec.bundled("commands"))) ?? []
    }
    func replaceCommands(_ values: [CleanupCommand]) {
        commands = values
        copiedID = nil
        selectVisibleRowIfNeeded()
    }
}
