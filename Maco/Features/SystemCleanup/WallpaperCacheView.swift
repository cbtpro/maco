import SwiftUI

struct WallpaperCacheView: View {
    @Environment(\.macoViewport) private var viewport
    @StateObject private var model: WallpaperCacheViewModel
    @State private var selection: String?
    init(model: WallpaperCacheViewModel? = nil) { _model = StateObject(wrappedValue: model ?? WallpaperCacheViewModel()) }

    var body: some View {
        DebugComponentBoundary("WallpaperCacheView") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L10n.tr("macOS 4K 视频壁纸")).font(.headline)
                    Spacer()
                    if model.isLoading { ProgressView().controlSize(.small) }
                    Button(L10n.tr("重新扫描")) { Task { await model.refresh() } }.disabled(model.isLoading)
                }
                HStack(spacing: 14) {
                    MacoMetricCard(title: "已下载视频", value: String(model.files), symbol: "video", compact: true)
                    MacoMetricCard(title: "逻辑容量", value: ByteCountFormatter.string(fromByteCount: model.bytes, countStyle: .file), symbol: "internaldrive", compact: true)
                }
                Text(L10n.tr("兼容系统 4K 下载目录及新版本用户视频缓存。仅统计 MOV/MP4 视频，保留壁纸清单、缩略图和设置。"))
                    .font(.caption).foregroundStyle(.secondary)
                Table(model.rows, selection: $selection) {
                    TableColumn(L10n.tr("缓存位置")) { row in Text(L10n.tr(row.location.name)).lineLimit(1).help(row.location.path) }.width(125)
                    TableColumn(L10n.tr("逻辑容量")) { row in
                        Text(row.state == .unreadable ? L10n.tr("无法读取") : ByteCountFormatter.string(fromByteCount: row.bytes, countStyle: .file)).monospacedDigit()
                    }.width(100)
                    TableColumn(L10n.tr("权限")) { row in Text(L10n.tr(row.location.requiresAdministrator ? "管理员" : "当前用户")) }.width(65)
                    TableColumn(L10n.tr("数据目录")) { row in Text(row.location.path).lineLimit(1).truncationMode(.middle).help(row.location.path) }.width(min: 120, ideal: 240)
                    TableColumn(L10n.tr("操作")) { row in
                        Menu {
                            Button(L10n.tr("复制清理命令")) { model.copy(row) }
                            Button(L10n.tr("在访达中显示")) { model.reveal(row) }.disabled(row.state == .missing)
                        } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).frame(width: 30)
                    }.width(50)
                }
                .tableStyle(.inset(alternatesRowBackgrounds: true)).macoTable()
                .frame(height: max(180, min(460, viewport.height * 0.42)))
                .contextMenu(forSelectionType: String.self) { ids in
                    if let id = ids.first, let row = model.rows.first(where: { $0.id == id }) {
                        Button(L10n.tr("复制清理命令")) { model.copy(row) }
                        Button(L10n.tr("在访达中显示")) { model.reveal(row) }.disabled(row.state == .missing)
                    }
                }
                if let row = model.rows.first(where: { $0.id == selection }) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(row.location.path).font(.caption).textSelection(.enabled)
                            Spacer()
                            Button(L10n.tr(model.copiedID == row.id ? "已复制" : "复制清理命令")) { model.copy(row) }
                        }
                        if row.state == .missing { Text(L10n.tr("此版本未使用该缓存目录。")).font(.caption).foregroundStyle(.secondary) }
                        if let issue = row.issue { Text(issue).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if model.hasUnreadable { Text(L10n.tr("部分目录无法读取，容量统计不完整。")).font(.caption).foregroundStyle(.secondary) }
                if let error = model.error { Text(error).font(.caption).foregroundStyle(.secondary) }
                if model.files == 0 && !model.isLoading && model.error == nil && !model.hasUnreadable {
                    Text(L10n.tr("未发现已下载的视频壁纸，无需清理。")).font(.callout).foregroundStyle(.secondary)
                }
                Text(L10n.tr("先切换到静态壁纸和非航拍屏保，避免自动重新下载。复制命令后在终端核对文件，输入 DELETE 确认；系统目录还需管理员授权。Maco 不自动提权或修改当前壁纸。"))
                    .font(.caption).foregroundStyle(.secondary)
            }.task { await model.refresh() }
        }
    }
}
