import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class MigrationProjectPolicyViewModel: ObservableObject {
    @Published private(set) var policy: MigrationProjectPolicy?
    @Published private(set) var preview: MigrationPolicyImport?
    @Published var message: String?
    @Published var error: String?
    let store: MigrationProjectPolicyStore
    private let changed: () -> Void
    init(store: MigrationProjectPolicyStore, changed: @escaping () -> Void) { self.store = store; self.changed = changed; reload() }
    private func reload() {
        do { policy = try store.load() } catch { self.error = error.localizedDescription }
    }
    func setEnabled(_ id: String, _ enabled: Bool) {
        do { try store.setEnabled(id, enabled: enabled); reload(); changed() }
        catch { self.error = error.localizedDescription }
    }
    func exportFile() {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "maco-project-policy.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let active = url.startAccessingSecurityScopedResource(); defer { if active { url.stopAccessingSecurityScopedResource() } }
        do {
            try store.exportData().write(to: url, options: .atomic)
            MigrationLog.shared.write("policy.exported", fields: ["file": url.path])
            message = L10n.tr("策略已导出，不包含目录授权和迁移历史。")
        } catch { self.error = error.localizedDescription }
    }
    func importFile() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let active = url.startAccessingSecurityScopedResource(); defer { if active { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 4 * 1024 * 1024 else { throw MigrationFailure("项目策略文件过大（最大 4 MB）。") }
            preview = try store.preview(Data(contentsOf: url))
            message = nil; error = nil
        } catch { self.error = error.localizedDescription }
    }
    func cancelPreview() { preview = nil }
    func applyPreview() {
        guard let preview else { return }
        do {
            try store.apply(preview); self.preview = nil; reload(); changed()
            message = L10n.tr("策略已合并。导入的目录需要本机授权，不会自动迁移文件。")
        } catch { self.error = error.localizedDescription }
    }
    func restorePrevious() {
        do { try store.restorePrevious(); preview = nil; reload(); changed(); message = L10n.tr("已恢复上一次策略配置，未更改数据文件。") }
        catch { self.error = error.localizedDescription }
    }
}

struct MigrationProjectPolicyView: View {
    @StateObject private var model: MigrationProjectPolicyViewModel
    let close: () -> Void
    init(store: MigrationProjectPolicyStore, changed: @escaping () -> Void, close: @escaping () -> Void) {
        _model = StateObject(wrappedValue: MigrationProjectPolicyViewModel(store: store, changed: changed)); self.close = close
    }
    private struct PolicyRow: Identifiable {
        let id: String
        let name: String
        let scope: String
        let enabled: Bool
    }
    private struct ChangeRow: Identifiable { let id: Int; let text: String }
    private var rows: [PolicyRow] {
        guard let policy = model.policy else { return [] }
        return MigrationProjectPolicyStore.profiles.map {
            PolicyRow(id: $0.rawValue, name: L10n.tr($0.titleKey), scope: L10n.tr("内置识别策略"), enabled: policy.builtinOverrides[$0.rawValue] ?? true)
        } + policy.customProjects.map {
            PolicyRow(id: $0.id.uuidString, name: $0.name, scope: $0.path, enabled: $0.enabled)
        }
    }
    var body: some View {
        DebugComponentBoundary("MigrationProjectPolicyView") {
            VStack(alignment: .leading, spacing: 18) {
                MacoSheetHeader(title: model.preview == nil ? "项目识别策略" : "检视导入变更",
                    subtitle: "策略控制识别与启用状态；升级保留自定义项目。", symbol: "slider.horizontal.3")
                HStack {
                    MacoStatusBadge(title: "v\(MigrationProjectPolicy.schemaVersion) · \(MigrationProjectPolicy.catalogRevision)", color: MacoPalette.accent)
                    Spacer()
                    Text(L10n.format("%d 个项目", rows.count)).font(.caption).foregroundStyle(MacoPalette.secondary)
                }
                if let preview = model.preview {
                    Table(preview.changes.enumerated().map { ChangeRow(id: $0.offset, text: $0.element) }) {
                        TableColumn(L10n.tr("序号")) { Text(String($0.id + 1)).monospacedDigit() }.width(55)
                        TableColumn(L10n.tr("变更内容")) { Text($0.text).textSelection(.enabled) }
                    }.macoTable().overlay {
                        if preview.changes.isEmpty { MacoEmptyState(title: "没有需要应用的变更。", symbol: "checkmark.circle") }
                    }
                    MacoNotice(text: "导入只修改配置，不授予目录权限、不移动或删除文件。新目录如未授权，请在项目列表修改目录并完成本机授权。")
                } else {
                    Table(rows) {
                        TableColumn(L10n.tr("启用")) { row in
                            Toggle(row.name, isOn: Binding(get: { row.enabled }, set: { model.setEnabled(row.id, $0) }))
                                .labelsHidden().toggleStyle(.checkbox)
                        }.width(55)
                        TableColumn(L10n.tr("项目名称"), value: \.name).width(min: 160, ideal: 210)
                        TableColumn(L10n.tr("类型或数据目录")) { row in
                            Text(row.scope).lineLimit(1).truncationMode(.middle).help(row.scope)
                        }
                    }.macoTable()
                    MacoNotice(text: "导入按标识合并，未列出的本地项目保留。适配器安全规则由软件维护。")
                }
                if let message = model.message { MacoNotice(text: message, color: MacoPalette.success, symbol: "checkmark.circle") }
                if let error = model.error { MacoNotice(text: error, color: MacoPalette.danger, symbol: "exclamationmark.triangle") }
                HStack {
                    if model.preview != nil {
                        Button(L10n.tr("取消导入")) { model.cancelPreview() }.keyboardShortcut(.cancelAction)
                        Spacer()
                        Button(L10n.tr("应用策略")) { model.applyPreview() }.buttonStyle(MacoButtonStyle(prominent: true))
                    } else {
                        Button(L10n.tr("导入策略…")) { model.importFile() }
                        Button(L10n.tr("导出策略…")) { model.exportFile() }
                        Button(L10n.tr("恢复上次配置")) { model.restorePrevious() }
                        Spacer()
                        Button(L10n.tr("完成"), action: close).keyboardShortcut(.cancelAction)
                    }
                }.macoInspectorFooter()
            }.macoSheet().frame(width: 780, height: 620)
        }
    }
}
