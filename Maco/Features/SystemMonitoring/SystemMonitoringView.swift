import SwiftUI

struct SystemMonitoringView: View {
    @StateObject private var model = SystemMonitorViewModel()
    @StateObject private var layout = DashboardLayoutModel(page: "monitoring")
    private var cards: [DashboardCardDescriptor] {
        [.init(id: "resources", title: L10n.tr("资源概况"), fullWidth: true)] +
        model.storageVolumes.map { .init(id: "disk:" + $0.id, title: $0.name) }
    }
    var body: some View {
        DebugComponentBoundary("SystemMonitoringView") {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    MacoPageHeader(title: "系统监控", subtitle: "内置与外置磁盘分别展示，实时观察负载和读写趋势。") {
                        MacoFlowLayout(spacing: 8) {
                            DashboardLayoutButton(model: layout)
                            Button(L10n.tr("刷新")) { Task { await model.refresh() } }
                        }
                    }
                    DashboardWorkspace(model: layout, cards: cards) { id in
                        if id == "resources" { resources }
                        else if let volume = model.storageVolumes.first(where: { "disk:" + $0.id == id }) {
                            StorageVolumeCard(volume: volume, diskActivity: model.diskActivity(for: volume),
                                              diskTrend: model.diskTrends[volume.id], minimumContentHeight: 400)
                        }
                    }
                    if model.snapshot != nil && model.storageVolumes.isEmpty {
                        Text(L10n.tr("暂时无法读取存储卷，请稍后刷新。")).foregroundStyle(.secondary)
                    }
                    Text(L10n.tr("由辅助进程采样，离开页面后停止界面刷新。定时采样可在自动化中设置。"))
                        .font(.callout).foregroundStyle(.secondary)
                    if let value = model.snapshot {
                        HStack { Text(L10n.tr("采样时间")); Text(value.timestamp, style: .time) }
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let error = model.error { Text(L10n.tr(error)).foregroundStyle(.red).textSelection(.enabled) }
                }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
            }.task { await model.observe() }
        }
    }
    private var resources: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(L10n.tr("资源概况")).font(.headline)
            if let value = model.snapshot {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 24) { metrics(value) }
                    VStack(alignment: .leading, spacing: 18) { metrics(value) }
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text(L10n.tr("采样中…")) }
            }
        }.frame(minHeight: 150, maxHeight: .infinity, alignment: .top).macoCard()
    }
    @ViewBuilder private func metrics(_ value: BackgroundSystemSnapshot) -> some View {
        metric("CPU 使用率", model.cpuUsage.map { String(format: "%.0f%%", $0 * 100) } ?? "—", fraction: model.cpuUsage)
        metric("活跃与已占用内存", bytes(Int64(clamping: value.activeMemory)),
               detail: L10n.tr("物理内存") + " " + bytes(Int64(clamping: value.physicalMemory)),
               fraction: Double(value.activeMemory) / Double(max(1, value.physicalMemory)))
        metric("系统负载（1 分钟）", String(format: "%.2f", value.loadAverage))
    }
    private func metric(_ title: String, _ value: String, detail: String = "", fraction: Double? = nil) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr(title)).font(.caption).foregroundStyle(MacoPalette.secondary)
            Text(value).font(.system(size: 30, weight: .regular, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            if let fraction { ProgressView(value: min(1, max(0, fraction))).tint(MacoPalette.accent) }
            if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(MacoPalette.secondary) }
        }.frame(minWidth: 210, maxWidth: .infinity, alignment: .leading)
    }
    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
}
