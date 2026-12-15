import SwiftUI
import Charts

struct OverviewView: View {
    @StateObject private var viewModel: OverviewViewModel
    @StateObject private var monitor = SystemMonitorViewModel()
    private let navigate: (AppSection) -> Void

    init(provider: SystemOverviewProviding = LocalSystemOverviewProvider(), navigate: @escaping (AppSection) -> Void = { _ in }) {
        _viewModel = StateObject(wrappedValue: OverviewViewModel(provider: provider, historyDirectory: OverviewCapacityHistory.defaultDirectory))
        self.navigate = navigate
    }
    private var internalVolume: StorageVolume? { viewModel.overview.volumes.first { $0.isInternal == true } }
    private var externalVolumes: [StorageVolume] { viewModel.overview.volumes.filter { $0.isInternal == false } }

    var body: some View {
        DebugComponentBoundary("OverviewView") {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    MacoPageHeader(title: "一切井然有序", subtitle: viewModel.overview.operatingSystem) {
                        Button { viewModel.refresh(); Task { await monitor.refresh() } } label: {
                            Label(L10n.tr("刷新"), systemImage: "arrow.clockwise")
                        }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 20, alignment: .top)], alignment: .leading, spacing: 20) {
                        if let internalVolume {
                            StorageVolumeCard(volume: internalVolume).frame(minHeight: 304, alignment: .top)
                        } else {
                            MacoEmptyState(title: "暂时无法读取存储卷，请稍后刷新。", symbol: "internaldrive").macoCard()
                        }
                        resourceSummary.frame(minHeight: 304, alignment: .top)
                        storageInsight.frame(minHeight: 304, alignment: .top)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 20) {
                            capacityChart.frame(minWidth: 360, maxWidth: .infinity)
                            attention.frame(width: 300)
                        }
                        VStack(spacing: 20) { capacityChart; attention }
                    }
                    if !externalVolumes.isEmpty {
                        Text(L10n.tr("外置磁盘")).font(.title3.weight(.medium))
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 20)], spacing: 20) {
                            ForEach(externalVolumes) { StorageVolumeCard(volume: $0) }
                        }
                    }
                    AIUsageDashboardView()
                    Text(L10n.tr("接入、弹出或重命名磁盘后会自动更新。")).font(.caption).foregroundStyle(MacoPalette.secondary)
                }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
            }
            .task { await viewModel.observeCapacity() }
            .task { await monitor.observe() }
        }
    }
    private var resourceSummary: some View {
        VStack(alignment: .leading, spacing: 21) {
            HStack { Text(L10n.tr("当前负载")).font(.headline); Spacer(); Image(systemName: "waveform.path.ecg").foregroundStyle(MacoPalette.accent) }
            resource("CPU", value: monitor.cpuUsage.map { String(format: "%.0f%%", $0 * 100) } ?? "—",
                     fraction: monitor.cpuUsage, color: MacoPalette.accent)
            resource(L10n.tr("活跃与已占用内存"),
                     value: monitor.snapshot.map { OverviewViewModel.storageString(Int64(clamping: $0.activeMemory)) } ?? "—",
                     fraction: monitor.snapshot.map { Double($0.activeMemory) / Double(max(1, $0.physicalMemory)) }, color: MacoPalette.success)
            HStack {
                Text(L10n.tr("系统负载（1 分钟）")).foregroundStyle(MacoPalette.secondary)
                Spacer()
                Text(monitor.snapshot.map { String(format: "%.2f", $0.loadAverage) } ?? "—").monospacedDigit()
            }.font(.caption)
            if let error = monitor.error { Text(L10n.tr(error)).font(.caption).foregroundStyle(MacoPalette.warning).lineLimit(3) }
            Button(L10n.tr("查看系统监控")) { navigate(.monitoring) }.controlSize(.small)
        }.macoCard()
    }
    private func resource(_ title: String, value: String, fraction: Double?, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption).foregroundStyle(MacoPalette.secondary)
            Text(value).font(.system(size: 27, weight: .regular, design: .rounded)).monospacedDigit()
            if let fraction { ProgressView(value: min(1, max(0, fraction))).tint(color) }
            else { Rectangle().fill(MacoPalette.soft).frame(height: 4).accessibilityLabel(L10n.tr("采样中…")) }
        }
    }
    private var storageInsight: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label(L10n.tr("空间建议"), systemImage: "sparkles").font(.caption.weight(.medium))
                .padding(.horizontal, 11).padding(.vertical, 7).background(.white.opacity(0.13), in: Capsule())
            Text(externalVolumes.first.map { OverviewViewModel.storageString($0.space.available) } ?? L10n.tr("更多空间"))
                .font(.system(size: 39, weight: .light, design: .rounded)).lineLimit(1).minimumScaleFactor(0.65)
            Text(L10n.tr(externalVolumes.isEmpty ? "把空间留给重要的事" : "让内置磁盘轻一点")).font(.title2.weight(.medium))
            Text(L10n.tr(externalVolumes.isEmpty ? "查看可重建缓存，或连接外置磁盘后检视迁移方案。" : "外置磁盘已连接。先检视应用目录、磁盘格式与方案，再决定迁移。"))
                .font(.callout).foregroundStyle(.white.opacity(0.9)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(L10n.tr(externalVolumes.isEmpty ? "检视清理建议" : "检视迁移项目")) {
                navigate(externalVolumes.isEmpty ? .cleanup : .storage)
            }.buttonStyle(MacoButtonStyle())
        }.foregroundStyle(.white).padding(22).frame(maxWidth: .infinity, alignment: .leading)
            .background(MacoPalette.insight, in: RoundedRectangle(cornerRadius: 22))
    }
    private var capacityChart: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(L10n.tr("空间变化")).font(.headline)
                Spacer()
                Text(L10n.tr("内置可用空间 · 近 7 天")).font(.caption).foregroundStyle(MacoPalette.secondary)
            }
            if viewModel.capacityHistory.count < 2 {
                MacoEmptyState(title: "开始记录空间变化", detail: "积累实际记录后显示趋势，不填充示例数据。", symbol: "chart.xyaxis.line")
                    .frame(minHeight: 180)
            } else {
                Chart(viewModel.capacityHistory) { point in
                    BarMark(x: .value(L10n.tr("时间"), point.timestamp),
                            y: .value(L10n.tr("可用空间"), Double(point.available) / 1_000_000_000))
                        .foregroundStyle(MacoPalette.accent.opacity(point.id == viewModel.capacityHistory.last?.id ? 1 : 0.4))
                        .cornerRadius(3)
                }
                .chartYAxisLabel("GB").chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
                .frame(height: 210)
            }
            if let notice = viewModel.historyNotice { Text(notice).font(.caption).foregroundStyle(MacoPalette.warning) }
            Text(L10n.tr("每小时保留实际容量记录，最多保存近 7 天。")).font(.caption).foregroundStyle(MacoPalette.secondary)
        }.macoCard()
    }
    private var attention: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(L10n.tr("需要你关注")).font(.headline)
            attentionRow("后台迁移任务", detail: "查看队列、进度与执行结果", symbol: "arrow.triangle.2.circlepath", target: .migrationTasks)
            Divider()
            attentionRow("磁盘与存储卷", detail: externalVolumes.isEmpty ? "未连接外置磁盘" : L10n.format("已连接 %d 个外置存储卷", externalVolumes.count), symbol: "externaldrive", target: .storage)
            Divider()
            attentionRow("AI 额度与余额", detail: "订阅额度与 API 余额分开查看", symbol: "sparkles", target: .assistant)
        }.macoCard()
    }
    private func attentionRow(_ title: String, detail: String, symbol: String, target: AppSection) -> some View {
        Button { navigate(target) } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol).foregroundStyle(MacoPalette.accent).frame(width: 30, height: 30)
                    .background(MacoPalette.accent.opacity(0.08), in: Circle())
                VStack(alignment: .leading, spacing: 7) {
                    Text(L10n.tr(title)).font(.callout.weight(.medium))
                    Text(L10n.tr(detail)).font(.caption).foregroundStyle(MacoPalette.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(MacoPalette.secondary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

#if DEBUG
@available(macOS 14.0, *)
#Preview("系统概览") { OverviewView(provider: PreviewFixtures.overview()).frame(width: 1150, height: 900).macoTheme() }
#endif
