import SwiftUI
import Charts

struct DiskIOChart: View {
    let trend: DiskIOTrend
    @State private var selectedID: Int?

    private var selected: DiskIOTrend.Point? { trend.points.first { $0.id == selectedID } }
    private var upperBound: Double {
        let peak = trend.points.map { max($0.rate.readBytesPerSecond, $0.rate.writeBytesPerSecond) }.max() ?? 0
        return max(1024, peak * 1.15)
    }

    var body: some View {
        DebugComponentBoundary("DiskIOChart") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    Text(L10n.tr("最近 5 分钟")).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    legend("读取速度", color: .blue, dashed: false)
                    legend("写入速度", color: .orange, dashed: true)
                }.font(.caption)

                plot.frame(height: 130)
                    .overlay {
                        if trend.points.isEmpty {
                            Text(L10n.tr("暂无有效采样")).font(.caption).foregroundStyle(.secondary)
                                .allowsHitTesting(false)
                        }
                    }

                Text(detail)
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var plot: some View {
        Chart {
            ForEach(trend.points) { point in
                LineMark(x: .value("Time", point.uptime - trend.latestUptime),
                         y: .value("Bytes/s", point.rate.readBytesPerSecond),
                         series: .value("Series", "read-\(point.segment)"))
                    .foregroundStyle(.blue).lineStyle(StrokeStyle(lineWidth: 1.8))
                LineMark(x: .value("Time", point.uptime - trend.latestUptime),
                         y: .value("Bytes/s", point.rate.writeBytesPerSecond),
                         series: .value("Series", "write-\(point.segment)"))
                    .foregroundStyle(.orange).lineStyle(StrokeStyle(lineWidth: 1.8, dash: [5, 3]))
            }
            if let point = selected ?? trend.points.last {
                PointMark(x: .value("Time", point.uptime - trend.latestUptime),
                          y: .value("Bytes/s", point.rate.readBytesPerSecond))
                    .foregroundStyle(.blue).symbolSize(18)
                PointMark(x: .value("Time", point.uptime - trend.latestUptime),
                          y: .value("Bytes/s", point.rate.writeBytesPerSecond))
                    .foregroundStyle(.orange).symbolSize(18)
            }
            if let selected {
                RuleMark(x: .value("Time", selected.uptime - trend.latestUptime))
                    .foregroundStyle(.secondary.opacity(0.4))
            }
        }
        .chartLegend(.hidden)
        .chartXScale(domain: -DiskIOTrend.duration...0)
        .chartYScale(domain: 0...upperBound)
        .chartXAxis {
            AxisMarks(values: [-300.0, -180.0, -60.0, 0.0]) { value in
                AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                AxisValueLabel {
                    if let seconds = value.as(Double.self) {
                        Text(seconds == 0 ? L10n.tr("现在") : L10n.format("%d 分钟前", Int(-seconds / 60)))
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                AxisValueLabel { if let bytes = value.as(Double.self) { Text(speed(bytes)) } }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location): select(location, proxy: proxy, geometry: geometry)
                        case .ended: selectedID = nil
                        }
                    }
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        select(value.location, proxy: proxy, geometry: geometry)
                    })
            }
        }
        .accessibilityLabel(L10n.tr("磁盘读写速度趋势"))
    }

    private func select(_ location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) {
        let frame = geometry[proxy.plotAreaFrame]
        guard frame.contains(location), let offset: Double = proxy.value(atX: location.x - frame.minX) else {
            selectedID = nil; return
        }
        selectedID = trend.nearest(to: trend.latestUptime + offset)?.id
    }

    private var detail: String {
        guard let selected else { return L10n.tr("悬停或拖动曲线查看历史读写速度") }
        return L10n.format("%d 秒前 · 读取 %@ · 写入 %@", Int(max(0, trend.latestUptime - selected.uptime)),
                           speed(selected.rate.readBytesPerSecond), speed(selected.rate.writeBytesPerSecond))
    }

    private func speed(_ value: Double) -> String {
        guard value.isFinite, value >= 0, value < Double(Int64.max) else { return "—" }
        if value == 0 { return "0 B/s" }
        return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .file) + "/s"
    }

    private func legend(_ title: String, color: Color, dashed: Bool) -> some View {
        HStack(spacing: 4) {
            Path { path in path.move(to: .init(x: 0, y: 3)); path.addLine(to: .init(x: 16, y: 3)) }
                .stroke(color, style: StrokeStyle(lineWidth: 2, dash: dashed ? [4, 2] : []))
                .frame(width: 16, height: 6).accessibilityHidden(true)
            Text(L10n.tr(title))
        }
    }
}
