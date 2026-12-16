import SwiftUI

/// User-confirmed cleanup lives here; disk management contains migration and recovery only.
struct RebuildableCacheView: View {
    @Environment(\.macoViewport) private var viewport
    @ObservedObject var model: StorageMigrationViewModel
    @State private var selection: String?
    private var rows: [MigrationCandidateRowViewModel] { model.cleanableCandidateRows }

    var body: some View {
        DebugComponentBoundary("RebuildableCacheView") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L10n.tr("可重建缓存")).font(.headline)
                    Spacer()
                    if model.isScanning { ProgressView().controlSize(.small) }
                    Button(L10n.tr("重新扫描")) { model.scan() }.disabled(!model.canChangeCandidateSelection)
                }
                Text(L10n.tr("支持在 Maco 中清理 npm、nvm 下载缓存和 Xcode 构建缓存。其他工具可在“清理命令”中查找。"))
                    .font(.callout).foregroundStyle(.secondary)
                Table(rows, selection: $selection) {
                    TableColumn(L10n.tr("项目")) { row in Text(row.name).lineLimit(1).help(row.name) }.width(145)
                    TableColumn(L10n.tr("逻辑容量")) { row in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.capacityText).monospacedDigit()
                            Text(row.capacityStatus).font(.caption2).foregroundStyle(.secondary)
                        }.help(row.capacityHelp)
                    }.width(110)
                    TableColumn(L10n.tr("数据目录")) { row in Text(row.sourcePath).lineLimit(1).truncationMode(.middle).help(row.sourcePath) }.width(min: 120, ideal: 280)
                    TableColumn(L10n.tr("操作")) { row in
                        Button(L10n.tr("清理…")) { model.requestCacheCleanup(row.id) }.controlSize(.small)
                    }.width(65)
                }
                .tableStyle(.inset(alternatesRowBackgrounds: true)).macoTable()
                .frame(height: max(180, min(460, viewport.height * 0.42)))
                .contextMenu(forSelectionType: String.self) { ids in
                    if ids.count == 1, let id = ids.first {
                        Button(L10n.tr("复制清理命令")) { model.copyCacheCleanupCommand(id) }
                        Button(L10n.tr("清理…")) { model.requestCacheCleanup(id) }
                    }
                }
                .overlay {
                    if rows.isEmpty && !model.isScanning { Text(L10n.tr("未发现支持直接清理的内置缓存。")).foregroundStyle(.secondary) }
                }
                .disabled(!model.canChangeCandidateSelection)
                if let row = rows.first(where: { $0.id == selection }) {
                    MacoInspectorRow(title: "数据目录") {
                        Text(row.sourcePath).font(.caption.monospaced()).textSelection(.enabled)
                        Button(L10n.tr("复制清理命令")) { model.copyCacheCleanupCommand(row.id) }
                    }.macoCard(padding: 14)
                }
                if let error = model.scanError { Text(error).font(.caption).foregroundStyle(.secondary) }
                if model.taskWindowSessionActive {
                    HStack {
                        Text(L10n.tr("磁盘任务已在独立窗口打开，可继续使用其他清理功能。"))
                        Spacer()
                        Button(L10n.tr("显示任务窗口")) { MigrationTaskWindowController.shared.showCurrent() }
                    }.font(.caption).foregroundStyle(.secondary)
                } else if model.isBusy && !model.isTransferring {
                    MigrationProgressTile(state: model.progressState, fallback: nil, showCancel: true, canCancel: model.canCancel, isPaused: model.isPaused) { model.cancel() }
                    Button(L10n.tr(model.isPaused ? "继续清理" : "暂停清理")) { model.togglePause() }.disabled(!model.canPause)
                }
                Text(L10n.tr("清理会永久删除可重建数据；优先调用工具清理命令，无对应命令时才删除白名单目录。每次执行前仍需确认。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .onAppear { model.scanIfNeeded(); model.setCapacityVisible(true) }
            .onDisappear { model.setCapacityVisible(false) }
        }
    }
}
