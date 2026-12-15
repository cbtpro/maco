import SwiftUI
import Charts
import UniformTypeIdentifiers

struct DashboardView: View {
    @ObservedObject private var store: MonitorStore
    @State private var draggingTargetID: MonitorTarget.ID?
    @State private var chartTimeRange: ChartTimeRange = .oneHour

    init(store: MonitorStore? = nil) {
        self.store = store ?? MonitorStore.shared
    }

    var body: some View {
        DebugComponentBoundary("DashboardView") {
            ScrollView {
                VStack(spacing: 20) {
                    statusOverview
                    if !store.isMonitoringActive {
                        HStack {
                            Text(L10n.tr("目标已启用不代表定时监控正在运行。"))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(L10n.tr("启动监控")) { store.startMonitoring() }
                        }
                    }
                    latencyChart
                    statisticsCards
                    targetGrid
                    recentEvents
                }
                .padding(24)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var statusColor: Color {
        switch store.networkStatus {
        case .online:      return .green
        case .offline:     return .red
        case .noWiFi:      return .yellow
        case .noEthernet:  return .yellow
        case .noNetwork:   return .gray
        case .checking:    return .yellow
        }
    }

    private var latencyColor: Color {
        guard let latency = store.currentLatencyMs else { return .gray }
        if latency < 50 { return .green }
        if latency < store.highLatencyThresholdMs { return .yellow }
        return .red
    }
}

// MARK: - Status Overview

private extension DashboardView {
    var statusOverview: some View {
        HStack(spacing: 16) {
            StatusCard(
                title: L10n.tr("网络状态"),
                value: store.networkStatus.label,
                icon: store.networkStatus.icon,
                color: statusColor
            )
            StatusCard(
                title: L10n.tr("网络延迟"),
                value: store.currentLatencyMs.map { String(format: "%.0f ms", $0) } ?? "--",
                icon: "gauge",
                color: latencyColor
            )
            StatusCard(
                title: L10n.tr("监控目标"),
                value: "\(store.targets.filter { $0.isOnline == true }.count) / \(store.targets.count)",
                icon: "target",
                color: .blue
            )
            StatusCard(
                title: L10n.tr("监控状态"),
                value: store.isMonitoringActive ? L10n.tr("运行中") : L10n.tr("已停止"),
                icon: store.isMonitoringActive ? "play.circle.fill" : "pause.circle.fill",
                color: store.isMonitoringActive ? .green : .gray
            )
        }
    }
}

// MARK: - Latency Chart

private extension DashboardView {
    var filteredChartResults: [CheckResult] {
        let results = store.checkResults.filter { $0.latencyMs != nil }
        if let seconds = chartTimeRange.seconds {
            let cutoff = Date().addingTimeInterval(-seconds)
            return results.filter { $0.timestamp >= cutoff }
        }
        return results
    }

    var latencyChart: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.tr("延迟趋势"))
                    .font(.headline)
                Spacer()
                Picker("", selection: $chartTimeRange) {
                    ForEach(ChartTimeRange.allCases, id: \.self) { range in
                        Text(range.label).tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 360)
            }

            let data = filteredChartResults
            if data.isEmpty {
                MonitoringEmptyState(
                    L10n.tr("暂无延迟数据"),
                    systemImage: "chart.line.uptrend.xyaxis",
                    description: Text(L10n.tr("开启监控后将在此显示延迟趋势图"))
                )
                .frame(height: 200)
            } else {
                Chart(data) { result in
                    LineMark(
                        x: .value(L10n.tr("时间"), result.timestamp),
                        y: .value(L10n.tr("延迟"), result.latencyMs!)
                    )
                    .foregroundStyle(by: .value(L10n.tr("目标"), result.targetName))
                    .interpolationMethod(.monotone)

                    AreaMark(
                        x: .value(L10n.tr("时间"), result.timestamp),
                        y: .value(L10n.tr("延迟"), result.latencyMs!)
                    )
                    .foregroundStyle(by: .value(L10n.tr("目标"), result.targetName))
                    .opacity(0.1)
                    .interpolationMethod(.monotone)
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 6)) { value in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.hour().minute())
                    }
                }
                .chartYAxis {
                    AxisMarks { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let ms = value.as(Double.self) {
                                Text("\(Int(ms))ms")
                            }
                        }
                    }
                }
                .frame(height: 220)
                .id(chartTimeRange)
            }
        }
        .padding(16)
        .background(MacoPalette.surface, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(MacoPalette.border, lineWidth: 1))
    }
}

// MARK: - Statistics

private extension DashboardView {
    var statisticsCards: some View {
        HStack(spacing: 16) {
            StatCard(
                title: L10n.tr("可用率"),
                value: availabilityText,
                icon: "checkmark.shield.fill",
                color: availabilityColor
            )
            StatCard(
                title: L10n.tr("平均延迟"),
                value: avgLatencyText,
                icon: "clock",
                color: .blue
            )
            StatCard(
                title: L10n.tr("最长中断"),
                value: longestOutageText,
                icon: "timer",
                color: .orange
            )
            StatCard(
                title: L10n.tr("检测次数"),
                value: "\(store.checkResults.count)",
                icon: "number",
                color: .purple
            )
        }
    }

    var availabilityText: String {
        guard !store.checkResults.isEmpty else { return "--" }
        let onlineCount = store.checkResults.filter { $0.isOnline }.count
        let pct = Double(onlineCount) / Double(store.checkResults.count) * 100
        return String(format: "%.1f%%", pct)
    }

    var availabilityColor: Color {
        guard !store.checkResults.isEmpty else { return .gray }
        let onlineCount = store.checkResults.filter { $0.isOnline }.count
        let pct = Double(onlineCount) / Double(store.checkResults.count) * 100
        if pct >= 99 { return .green }
        if pct >= 95 { return .yellow }
        return .red
    }

    var avgLatencyText: String {
        let latencies = store.checkResults.compactMap { $0.latencyMs }
        guard !latencies.isEmpty else { return "--" }
        let avg = latencies.reduce(0, +) / Double(latencies.count)
        return String(format: "%.0f ms", avg)
    }

    var longestOutageText: String {
        // Find the longest consecutive offline streak per target
        var maxDuration: TimeInterval = 0

        let targetIds = Set(store.checkResults.map { $0.targetId })
        for targetId in targetIds {
            let targetResults = store.checkResults
                .filter { $0.targetId == targetId }
                .sorted { $0.timestamp < $1.timestamp }

            var streakStart: Date?
            for result in targetResults {
                if !result.isOnline {
                    if streakStart == nil { streakStart = result.timestamp }
                } else {
                    if let start = streakStart {
                        let duration = result.timestamp.timeIntervalSince(start)
                        maxDuration = max(maxDuration, duration)
                    }
                    streakStart = nil
                }
            }
            // If still in a streak at the end
            if let start = streakStart, let lastDate = targetResults.last?.timestamp {
                let duration = lastDate.timeIntervalSince(start)
                maxDuration = max(maxDuration, duration)
            }
        }

        if maxDuration == 0 { return L10n.tr("无中断") }
        return formatDuration(maxDuration)
    }

    func formatDuration(_ interval: TimeInterval) -> String {
        if interval < 60 {
            return L10n.format("%@秒", String(Int(interval)))
        } else if interval < 3600 {
            return L10n.format("%@分%@秒", String(Int(interval / 60)), String(Int(interval.truncatingRemainder(dividingBy: 60))))
        } else {
            let hours = Int(interval / 3600)
            let mins = Int(interval.truncatingRemainder(dividingBy: 3600) / 60)
            return L10n.format("%@小时%@分", String(hours), String(mins))
        }
    }
}

// MARK: - Target Grid

private extension DashboardView {
    var targetGrid: some View {
        Group {
            if !store.targets.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(L10n.tr("监控目标"))
                            .font(.headline)
                        Spacer()
                        Button {
                            let csv = store.exportCSV()
                            let panel = NSSavePanel()
                            panel.allowedContentTypes = [.commaSeparatedText]
                            panel.nameFieldStringValue = "maco-network-export.csv"
                            if panel.runModal() == .OK, let url = panel.url {
                                try? csv.write(to: url, atomically: true, encoding: .utf8)
                            }
                        } label: {
                            Label(L10n.tr("导出 CSV"), systemImage: "square.and.arrow.up")
                        }
                        .controlSize(.small)
                    }

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 220), spacing: 12)],
                        spacing: 12
                    ) {
                        ForEach(store.targets) { target in
                            TargetStatusCard(
                                target: target,
                                isOn: Binding(
                                    get: { store.targets.first(where: { $0.id == target.id })?.isEnabled ?? target.isEnabled },
                                    set: { _ in store.toggleTargetEnabled(id: target.id) }
                                )
                            )
                                .opacity(draggingTargetID == target.id ? 0.4 : 1.0)
                                .draggable(target) {
                                    TargetStatusCard(
                                        target: target,
                                        isOn: .constant(target.isEnabled)
                                    )
                                        .frame(width: 220)
                                        .opacity(0.8)
                                }
                                .dropDestination(for: MonitorTarget.self) { items, _ in
                                    guard let dragged = items.first,
                                          let destIndex = store.targets.firstIndex(where: { $0.id == target.id }) else {
                                        return false
                                    }
                                    store.moveTarget(id: dragged.id, to: destIndex)
                                    draggingTargetID = nil
                                    return true
                                } isTargeted: { isTargeted in
                                    if isTargeted {
                                        draggingTargetID = target.id
                                    }
                                }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Recent Events

private extension DashboardView {
    var recentEvents: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.tr("最近事件"))
                    .font(.headline)
                Spacer()
                if !store.events.isEmpty {
                    Text(L10n.format("共 %@ 条", String(store.events.count)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if store.events.isEmpty {
                MonitoringEmptyState(
                    L10n.tr("暂无事件"),
                    systemImage: "tray",
                    description: Text(L10n.tr("开启监控后将在此显示网络事件"))
                )
                .frame(height: 120)
            } else {
                VStack(spacing: 0) {
                    ForEach(store.events.prefix(20)) { event in
                        EventRow(event: event)
                        if event.id != store.events.prefix(20).last?.id {
                            Divider()
                        }
                    }
                }
                .background(MacoPalette.surface, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }
}

// MARK: - Status Card

struct StatusCard: View {
    let title: String
    let value: String
    let icon: String
    let color: Color

    var body: some View {
        DebugComponentBoundary("StatusCard") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: icon)
                        .font(.title3)
                        .foregroundStyle(color)
                    Spacer()
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text(value)
                    .font(.title2)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MacoPalette.surface, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(MacoPalette.border, lineWidth: 1))
        }
    }
}

// MARK: - Stat Card

struct StatCard: View {
    let title: String
    let value: String
    let icon: String
    let color: Color

    var body: some View {
        DebugComponentBoundary("StatCard") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: icon)
                        .font(.title3)
                        .foregroundStyle(color)
                    Spacer()
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text(value)
                    .font(.title3)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MacoPalette.surface, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(MacoPalette.border, lineWidth: 1))
        }
    }
}

// MARK: - Target Status Card

struct TargetStatusCard: View {
    let target: MonitorTarget
    @Binding var isOn: Bool

    var body: some View {
        DebugComponentBoundary("TargetStatusCard") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 8, height: 8)
                    Text(target.name)
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    Spacer()
                    Toggle("", isOn: $isOn)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                }

                HStack {
                    Text(target.type.label)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                    Spacer()
                }

                Text(target.address)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack {
                    if !isOn {
                        Text(L10n.tr("已暂停"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let latency = target.latencyMs {
                        Text(String(format: "%.0f ms", latency))
                            .font(.caption)
                            .monospacedDigit()
                    } else {
                        Text("--")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if let date = target.lastChecked {
                        Text(date, style: .relative)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(12)
            .opacity(isOn ? 1.0 : 0.55)
            .background(MacoPalette.surface, in: RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(dotColor.opacity(isOn ? 0.3 : 0.1), lineWidth: 1)
            )
        }
    }

    private var dotColor: Color {
        if !isOn { return .gray }
        if target.isOnline == nil { return .gray }
        return target.isOnline! ? .green : .red
    }
}

// MARK: - Event Row

struct EventRow: View {
    let event: AppEvent

    var body: some View {
        DebugComponentBoundary("EventRow") {
            HStack(spacing: 12) {
                Image(systemName: event.icon)
                    .foregroundStyle(eventColor)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title)
                        .font(.subheadline)
                    Text(event.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(event.timestamp, style: .relative)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private var eventColor: Color {
        switch event.color {
        case .green: return .green
        case .red: return .red
        case .yellow: return .yellow
        case .blue: return .blue
        }
    }
}

#if DEBUG
@available(macOS 14.0, *)
#Preview("网络概览") {
    DashboardView(store: PreviewFixtures.network())
        .frame(width: 820, height: 640)
}
#endif
