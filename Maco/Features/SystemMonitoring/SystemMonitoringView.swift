import SwiftUI

struct SystemMonitoringView: View {
    @StateObject private var model = SystemMonitorViewModel()
    var body: some View {
        DebugComponentBoundary("SystemMonitoringView") {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    MacoPageHeader(title: "系统监控", subtitle: "内置与外置磁盘分别展示，实时观察负载和读写趋势。") {
                        Button(L10n.tr("刷新")) { Task { await model.refresh() } }
                    }
                    if let value = model.snapshot {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 20, alignment: .top)], spacing: 20) {
                            MacoMetricCard(title: "CPU 使用率", value: model.cpuUsage.map { String(format: "%.0f%%", $0 * 100) } ?? "—",
                                           symbol: "cpu", fraction: model.cpuUsage)
                            MacoMetricCard(title: "活跃与已占用内存", value: bytes(Int64(clamping: value.activeMemory)),
                                           detail: L10n.tr("物理内存") + " " + bytes(Int64(clamping: value.physicalMemory)),
                                           symbol: "memorychip", color: MacoPalette.success,
                                           fraction: Double(value.activeMemory) / Double(max(1, value.physicalMemory)))
                            MacoMetricCard(title: "系统负载（1 分钟）", value: String(format: "%.2f", value.loadAverage), symbol: "waveform.path.ecg")
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            Text(L10n.tr("磁盘与存储卷")).font(.headline)
                            if model.storageVolumes.isEmpty {
                                Text(L10n.tr("暂时无法读取存储卷，请稍后刷新。"))
                                    .foregroundStyle(.secondary)
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 360), spacing: 20, alignment: .top)],
                                      alignment: .leading, spacing: 20) { diskCards }
                        }
                        Text(L10n.tr("由辅助进程采样，离开页面后停止界面刷新。定时采样可在自动化中设置。"))
                            .font(.callout).foregroundStyle(.secondary)
                        HStack {
                            Text(L10n.tr("采样时间"))
                            Text(value.timestamp, style: .time)
                        }.font(.caption).foregroundStyle(.secondary)
                    } else if model.error == nil { ProgressView() }
                    if let error = model.error { Text(L10n.tr(error)).foregroundStyle(.red).textSelection(.enabled) }
                }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
            }.task { await model.observe() }
        }
    }
    private var diskCards: some View {
        ForEach(model.storageVolumes) { volume in
            StorageVolumeCard(volume: volume, diskActivity: model.diskActivity(for: volume),
                              diskTrend: model.diskTrends[volume.id])
                .frame(maxWidth: .infinity)
        }
    }
    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
}
