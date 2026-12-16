import SwiftUI

struct SystemCleanupView: View {
    @Environment(\.macoViewport) private var viewport
    @StateObject private var model = CleanupCommandViewModel(commands: [])
    @StateObject private var plans = SpaceReclaimViewModel(plans: [])
    @StateObject private var csv = CleanupCSVViewModel()
    @ObservedObject private var migration = StorageMigrationViewModel.shared
    @SceneStorage("systemCleanup.section") private var section = "plans"

    @State private var showingCSV = false
    @State private var csvReloadRequested = false

    private let onOpenLogs: () -> Void
    private let onOpenMigration: () -> Void
    private let initialSection: String?
    init(initialSection: String? = nil, onOpenLogs: @escaping () -> Void = {}, onOpenMigration: @escaping () -> Void = {}) {
        self.initialSection = initialSection; self.onOpenLogs = onOpenLogs; self.onOpenMigration = onOpenMigration
    }

    var body: some View {
        DebugComponentBoundary("SystemCleanupView") {
            ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    MacoPageHeader(title: "系统清理", subtitle: "按数据类型选择空间方案、缓存清理或工具命令。") {
                        HStack(spacing: 8) {
                        Button { showingCSV = true } label: { Label(L10n.tr("CSV 配置"), systemImage: "tablecells") }
                        Button(action: onOpenLogs) { Label(L10n.tr("操作日志"), systemImage: "list.bullet.rectangle") }
                    }
                    }
                    Picker(L10n.tr("系统清理功能"), selection: $section) {
                        Text(L10n.tr("空间方案")).tag("plans")
                        Text(L10n.tr("清理缓存")).tag("caches")
                        Text(L10n.tr("视频壁纸")).tag("wallpapers")
                        Text(L10n.tr("清理命令")).tag("commands")
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 440)
                }
                if section == "commands" {
                MacoFlowLayout(spacing: 12) {
                    Picker(L10n.tr("分类"), selection: $model.category) {
                        Text(L10n.tr("全部分类")).tag(CleanupCommandCategory?.none)
                        ForEach(CleanupCommandCategory.allCases) { Text($0.title).tag(Optional($0)) }
                    }.frame(width: 220)
                    TextField(L10n.tr("搜索工具、命令或范围"), text: $model.query)
                        .textFieldStyle(.roundedBorder).frame(width: 220)
                }
                Table(model.rows, selection: $model.selectedID) {
                    TableColumn(L10n.tr("项目")) { row in Text(row.title).fontWeight(.medium).lineLimit(1).help(row.title) }.width(145)
                    TableColumn(L10n.tr("程序名称")) { row in Text(row.programs).lineLimit(1).help(row.programs) }.width(90)
                    TableColumn(L10n.tr("受影响目录")) { row in Text(row.directories).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(row.directories) }.width(min: 110, ideal: 200)
                    TableColumn(L10n.tr("清理命令或定位")) { row in
                        Text(row.command).font(.system(.callout, design: .monospaced))
                            .lineLimit(1).truncationMode(.middle).help(row.command)
                    }.width(min: 110, ideal: 240)
                    TableColumn(L10n.tr("操作")) { row in
                        Button { model.copy(row.id) } label: {
                            Image(systemName: model.copiedID == row.id ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.borderless).help(L10n.tr(model.copiedID == row.id ? "已复制" : "复制清理命令"))
                        .accessibilityLabel(L10n.tr(model.copiedID == row.id ? "已复制" : "复制清理命令"))
                    }.width(50)
                }
                .tableStyle(.inset(alternatesRowBackgrounds: true)).macoTable()
                .frame(height: max(180, min(460, viewport.height * 0.42)))
                .contextMenu(forSelectionType: String.self) { ids in
                    if ids.count == 1, let id = ids.first {
                        Button(L10n.tr("复制清理命令")) { model.copy(id) }
                    }
                }
                .overlay {
                    if model.rows.isEmpty { Text(L10n.tr("没有匹配的清理命令")).foregroundStyle(.secondary) }
                }
                HStack {
                    Text(L10n.format("%d 条命令", model.rows.count))
                    Spacer()
                    Text(L10n.tr("单击查看方法与注意事项 · 右键或行内按钮复制"))
                }.font(.caption).foregroundStyle(.secondary)
                if let selected = model.selected {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(selected.title).font(.headline)
                            Text(selected.scope).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            if let url = selected.documentation { Link(L10n.tr("文档与参考"), destination: url).font(.caption) }
                            Button(L10n.tr(model.copiedID == selected.id ? "已复制" : "复制命令")) { model.copy(selected.id) }
                        }
                        if selected.command.contains("\n") || selected.command.count + selected.directories.count + selected.programs.count + selected.effect.count + selected.caution.count > 320 {
                            ScrollView { commandDetails(selected) }.frame(height: 120)
                        } else { commandDetails(selected) }
                    }
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(MacoPalette.surface, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(MacoPalette.border, lineWidth: 1))
                }
                Text(L10n.tr("复制不会执行。应用内与手动管理的命令仅定位目录或检查数据；请按详情操作。其他清理命令可能永久删除数据，执行前核对范围并停止相关任务。"))
                    .font(.caption).foregroundStyle(.secondary)
                } else if section == "plans" {
                    SpaceReclaimView(model: plans) { route in
                        switch route {
                        case .migration: onOpenMigration()
                        case .caches: section = "caches"
                        case .wallpapers: section = "wallpapers"
                        case .command(let id):
                            if model.commands.contains(where: { $0.id == id }) { model.showCommand(id); section = "commands" }
                            else { csv.notifyMissingCommand(id) }
                        }
                    }
                } else if section == "wallpapers" {
                    WallpaperCacheView()
                } else {
                    RebuildableCacheView(model: migration)
                }
            }
            .onAppear {
                if let initialSection { section = initialSection }
                if !csv.loaded { reloadCSV() }
            }
            .sheet(isPresented: $showingCSV, onDismiss: {
                if csvReloadRequested { csvReloadRequested = false; reloadCSV() }
            }) {
                CleanupCSVManagementView(model: csv, reload: { csvReloadRequested = true; showingCSV = false })
            }
            .sheet(isPresented: $csv.showingMessage) {
                VStack(alignment: .leading, spacing: 18) {
                    MacoSheetHeader(title: "CSV 配置提示", subtitle: "请核对文件格式、错误位置与备份结果。", symbol: "exclamationmark.triangle")
                    ScrollView { Text(csv.message ?? "").font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).macoCard() }
                    HStack {
                        Button(L10n.tr("打开 CSV 目录")) { csv.reveal() }
                        Spacer()
                        Button(L10n.tr("完成")) { csv.showingMessage = false }.buttonStyle(MacoButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
                    }.macoInspectorFooter()
                }.macoSheet().frame(width: 620, height: 420)
            }
            .sheet(isPresented: Binding(get: { migration.pendingCacheCleanup != nil }, set: { if !$0 { migration.cancelCacheCleanup() } })) {
                VStack(alignment: .leading, spacing: 18) {
                    MacoSheetHeader(title: "检视清理操作", subtitle: "永久删除可重建缓存；执行前请核对受影响目录。", symbol: "trash")
                    ScrollView { Text(migration.cacheCleanupConfirmationMessage).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).macoCard() }
                    HStack {
                        Button(L10n.tr("取消")) { migration.cancelCacheCleanup() }.keyboardShortcut(.cancelAction)
                        Spacer()
                        Button(L10n.tr("永久删除缓存，下次重新下载或构建"), role: .destructive) { migration.confirmCacheCleanup() }
                            .disabled(!migration.canChangeCandidateSelection)
                    }.macoInspectorFooter()
                }.macoSheet().frame(width: 660, height: 440)
            }
            .sheet(item: Binding(get: { migration.cacheCleanupResult }, set: { if $0 == nil { migration.dismissCacheCleanupResult() } })) { result in
                VStack(alignment: .leading, spacing: 18) {
                    MacoSheetHeader(title: result.succeeded ? "清理完成" : "清理操作未完成", symbol: result.succeeded ? "checkmark.seal" : "exclamationmark.triangle")
                    MacoInspectorRow(title: "受影响目录") { Text(result.source).font(.caption.monospaced()).textSelection(.enabled) }.macoCard()
                    ScrollView { MacoNotice(text: result.message, color: result.succeeded ? MacoPalette.success : MacoPalette.danger) }
                    HStack {
                        Button(L10n.tr("操作日志")) { migration.dismissCacheCleanupResult(); onOpenLogs() }
                        Spacer()
                        Button(L10n.tr("完成")) { migration.dismissCacheCleanupResult() }.buttonStyle(MacoButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
                    }.macoInspectorFooter()
                }.macoSheet().frame(width: 640, height: 400)
            }
            .alert(L10n.tr("清理操作未完成"), isPresented: Binding(get: { migration.errorMessage != nil }, set: { if !$0 { migration.errorMessage = nil } })) {
                Button(L10n.tr("好")) { migration.errorMessage = nil }
            } message: { Text(migration.errorMessage ?? "") }
            .padding(24).navigationTitle(L10n.tr("系统清理"))
            }
        }
    }
    private func reloadCSV() {
        csv.load()
        model.replaceCommands(csv.commands)
        plans.replacePlans(csv.plans, commands: csv.commands)
    }
    private func commandDetails(_ row: CleanupCommand) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.format("程序：%@", row.programs)).font(.caption).textSelection(.enabled)
            Text(L10n.format("受影响目录：%@", row.directories)).font(.caption).textSelection(.enabled)
            Text(row.command).font(.system(.callout, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            Text(row.effect).font(.callout)
            Label(row.caution, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
        }
    }

}

private struct CleanupCSVManagementView: View {
    @ObservedObject var model: CleanupCSVViewModel
    let reload: () -> Void
    @Environment(\.dismiss) private var dismiss
    private struct FileRow: Identifiable { let id: String; let title: String; let count: Int }
    private var rows: [FileRow] { [.init(id: "plans", title: L10n.tr("空间方案"), count: model.plans.count), .init(id: "commands", title: L10n.tr("清理命令"), count: model.commands.count)] }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            MacoSheetHeader(title: "维护清理 CSV", subtitle: "表格内容来自本机 CSV，可编辑并重新加载。", symbol: "tablecells")
            Text(model.directory.path).font(.caption.monospaced()).foregroundStyle(MacoPalette.secondary).textSelection(.enabled)
            Table(rows) {
                TableColumn(L10n.tr("文件")) { Text($0.id + ".csv").font(.callout.monospaced()) }.width(150)
                TableColumn(L10n.tr("内容"), value: \.title)
                TableColumn(L10n.tr("已加载")) { Text(String($0.count)).monospacedDigit() }.width(65)
                TableColumn(L10n.tr("操作")) { row in Button(L10n.tr("编辑")) { model.edit(row.id) } }.width(70)
            }.macoTable()
            MacoNotice(text: "CSV 格式错误时会提示并备份原文件，再恢复默认配置；备份失败不会覆盖原文件。")
            HStack {
                Button(L10n.tr("打开 CSV 目录")) { model.reveal() }
                Button(L10n.tr("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.tr("重新加载 CSV"), action: reload).buttonStyle(MacoButtonStyle(prominent: true))
            }.macoInspectorFooter()
        }.macoSheet().frame(width: 680, height: 420)
    }
}
