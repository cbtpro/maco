import SwiftUI

/// Table composition only: presentation comes from row view models; intents go to the feature view model.
struct MigrationCandidatesTableView: View {
    @ObservedObject var model: StorageMigrationViewModel
    var maximumHeight: CGFloat = 420
    @State private var showingPolicies = false
    @State private var editor: MigrationDirectoryDraft?

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(MacoPalette.secondary)
            TextField(L10n.tr("搜索项目或目录"), text: $model.candidateQuery).textFieldStyle(.plain)
            if !model.candidateQuery.isEmpty {
                Button { model.candidateQuery = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel(L10n.tr("清除搜索"))
            }
        }.padding(9).background(MacoPalette.canvas, in: RoundedRectangle(cornerRadius: 9))
            .frame(minWidth: 180, idealWidth: 240, maxWidth: 280).disabled(!model.canChangeCandidateSelection)
    }
    private var selectionActions: some View {
        HStack(spacing: 10) {
            Button(L10n.tr("全选可迁移项目")) { model.selectAllVisibleCandidates() }
                .disabled(!model.canChangeCandidateSelection || model.visibleBatchCandidates.isEmpty)
            if !model.candidateTableSelectionIDs.isEmpty {
                Button(L10n.tr("清空选择")) { model.clearCandidateSelection() }.disabled(!model.canChangeCandidateSelection)
            }
            if model.isScanning { ProgressView().controlSize(.small) }
        }.controlSize(.small)
    }

    private var selection: Binding<Set<String>> {
        Binding(get: { model.candidateTableSelectionIDs }, set: { model.setCandidateTableSelection($0) })
    }

    var body: some View {
        DebugComponentBoundary("MigrationCandidatesTableView") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text(L10n.tr("迁移项目")).font(.title3.weight(.medium))
                    Spacer(minLength: 8)
                    if model.projectPolicies != nil {
                        Button(L10n.tr("项目策略…")) { showingPolicies = true }.disabled(!model.canChangeCandidateSelection)
                    }
                    Button { editor = .init() } label: { Label(L10n.tr("添加项目"), systemImage: "plus") }
                        .disabled(!model.canChangeCandidateSelection)
                    Button { model.scan() } label: { Image(systemName: "arrow.clockwise") }
                        .help(L10n.tr("重新扫描")).accessibilityLabel(L10n.tr("重新扫描"))
                        .disabled(!model.canChangeCandidateSelection)
                }
                ViewThatFits(in: .horizontal) {
                    HStack { searchField; Spacer(); selectionActions }
                    VStack(alignment: .leading, spacing: 10) { searchField; selectionActions }
                }
                if let error = model.scanError { Text(error).font(.callout).foregroundStyle(.secondary) }
                if model.candidates.isEmpty && !model.isScanning {
                    Text(L10n.tr("未发现支持的内置数据。可检查应用是否安装，或使用高级自定义迁移。"))
                        .foregroundStyle(.secondary)
                } else {
                    candidateTable
                }
                HStack {
                    Text(L10n.format("%d 个项目", model.candidateRows.count))
                    Spacer()
                    Text(L10n.tr("⌘ / Shift 多选 · 先检查方案再迁移"))
                }.font(.caption).foregroundStyle(.secondary)
                if let row = model.focusedCandidateRow {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(row.name).fontWeight(.medium)
                            Text(row.sourcePath).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                .help(row.sourcePath).textSelection(.enabled)
                        }
                        if row.resolvedPath != row.sourcePath {
                            Text(L10n.format("实际位置：%@", row.resolvedPath)).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).help(row.resolvedPath).textSelection(.enabled)
                        }
                        DisclosureGroup(L10n.tr("项目说明")) { Text(row.detail).foregroundStyle(.secondary).padding(.top, 4) }
                    }
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(MacoPalette.surface, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(MacoPalette.border, lineWidth: 1))
                }
            }
            .sheet(isPresented: $showingPolicies) {
                if let store = model.projectPolicies {
                    MigrationProjectPolicyView(store: store, changed: { model.projectPolicyChanged() }) { showingPolicies = false }
                }
            }
            .sheet(item: $editor) { draft in
                MigrationDirectoryEditor(model: model, draft: draft) { editor = nil }
            }
        }
    }

    private var candidateTable: some View {
        Table(model.candidateRows, selection: selection, sortOrder: $model.candidateSortOrder) {
            TableColumn(L10n.tr("项目"), value: \.name) { row in
                HStack(spacing: 6) {
                    Toggle("", isOn: Binding(get: { model.candidateTableSelectionIDs.contains(row.id) },
                        set: { model.toggleBatchCandidate(row.id, selected: $0) }))
                        .labelsHidden().toggleStyle(.checkbox)
                        .accessibilityLabel(L10n.tr("选择迁移项目") + " · " + row.name)
                        .disabled(!model.candidates.contains { $0.id == row.id && $0.state == .ready })
                    Text(row.name).fontWeight(.medium).lineLimit(1).help(row.detail)
                }.contextMenu { directoryMenu(row.id) }
            }.width(185)
            TableColumn(L10n.tr("逻辑容量"), value: \.capacitySortValue) { row in
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.capacityText).monospacedDigit().lineLimit(1)
                    Text(row.capacityStatus).font(.caption2).foregroundStyle(.secondary)
                }.help(row.capacityHelp)
            }.width(110)
            TableColumn(L10n.tr("状态"), value: \.statusText) { row in
                Label(row.statusText, systemImage: row.statusSymbol).lineLimit(1).help(row.statusText)
            }.width(110)
            TableColumn(L10n.tr("数据目录"), value: \.sourcePath) { row in
                HStack(spacing: 6) {
                    Text(row.sourcePath).lineLimit(1).truncationMode(.middle).help(row.sourcePath)
                    Spacer(minLength: 0)
                    Button { edit(row.id) } label: { Image(systemName: "pencil") }
                        .buttonStyle(.borderless).help(L10n.tr("修改数据目录"))
                        .accessibilityLabel(L10n.tr("修改数据目录") + " · " + row.name)
                }.contextMenu { directoryMenu(row.id) }
            }.width(min: 100, ideal: 120)

        }
        .onAppear { model.setCapacityVisible(true) }
        .onDisappear { model.setCapacityVisible(false) }
        .tableStyle(.inset(alternatesRowBackgrounds: true)).macoTable()
        .frame(height: min(maximumHeight, max(150, CGFloat(model.candidateRows.count) * 38 + 32)))
        .overlay {
            if model.candidateRows.isEmpty && !model.isScanning { Text(L10n.tr("没有匹配的迁移项目")).foregroundStyle(.secondary) }
        }
        .disabled(!model.canChangeCandidateSelection)
    }

    private func edit(_ id: String) {
        guard let item = model.candidates.first(where: { $0.id == id }) else { return }
        editor = .init(candidateID: item.id, name: item.title, path: item.sourcePath)
    }
    @ViewBuilder private func directoryMenu(_ id: String) -> some View {
        if let item = model.candidates.first(where: { $0.id == id }), item.profile == .androidSDK, item.state == .external {
            Button(L10n.tr("迁回内置磁盘…")) { model.prepareExternalSDKRestore(item) }
                .disabled(model.isBusy || model.preparingExternalSDK)
        }
        Button(L10n.tr("修改数据目录")) { edit(id) }
        if let item = model.candidates.first(where: { $0.id == id }), model.isCustomDirectory(item) {
            Button(L10n.tr("移除自定义项目（保留文件）")) { model.removeDirectoryItem(item) }
        }
    }
}

private struct MigrationDirectoryDraft: Identifiable {
    let id = UUID()
    var candidateID: String? = nil
    var name = ""
    var path = ""
}

private struct MigrationDirectoryEditor: View {
    @ObservedObject var model: StorageMigrationViewModel
    let draft: MigrationDirectoryDraft
    let close: () -> Void
    @State private var name: String
    @State private var path: String
    @State private var error: String?

    init(model: StorageMigrationViewModel, draft: MigrationDirectoryDraft, close: @escaping () -> Void) {
        self.model = model; self.draft = draft; self.close = close
        _name = State(initialValue: draft.name); _path = State(initialValue: draft.path)
    }
    var body: some View {
        DebugComponentBoundary("MigrationDirectoryEditor") {
            VStack(alignment: .leading, spacing: 14) {
                MacoSheetHeader(title: draft.candidateID == nil ? "添加迁移项目" : "修改数据目录", subtitle: "容量和状态自动检测；保存不会移动文件。", symbol: "folder.badge.plus")
                Text(L10n.tr("项目名称")).font(.callout)
                TextField(L10n.tr("项目名称"), text: $name).textFieldStyle(.roundedBorder)
                Text(L10n.tr("数据目录")).font(.callout)
                HStack {
                    TextField("~/Library/…", text: $path).textFieldStyle(.roundedBorder)
                    Button(L10n.tr("选择目录…")) {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
                        if !path.isEmpty { panel.directoryURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
                        if panel.runModal() == .OK, let url = panel.url { path = url.path }
                    }
                }
                Text(L10n.tr("容量和状态自动检测。保存只更新项目，不移动文件；自定义目录使用通用迁移规则，迁移前请自行停止相关应用。"))
                    .font(.caption).foregroundStyle(.secondary)
                if let error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
                Divider()
                HStack {
                    Button(L10n.tr("取消"), action: close).keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(L10n.tr("保存")) {
                        do { try model.saveDirectoryItem(name: name, path: path, replacingID: draft.candidateID); close() }
                        catch is CancellationError { }
                        catch { self.error = error.localizedDescription }
                    }.buttonStyle(MacoButtonStyle(prominent: true)).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || path.isEmpty || !model.canChangeCandidateSelection)
                }
            }.macoSheet().frame(width: 620)
        }
    }
}
