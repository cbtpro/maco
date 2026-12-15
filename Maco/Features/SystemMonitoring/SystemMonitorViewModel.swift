import Combine
import Foundation

@MainActor
final class SystemMonitorViewModel: ObservableObject {
    @Published private(set) var snapshot: BackgroundSystemSnapshot?
    @Published private(set) var cpuUsage: Double?
    @Published private(set) var error: String?
    @Published private(set) var diskRates: [String: DiskIORate] = [:]
    @Published private(set) var diskTrends: [String: DiskIOTrend] = [:]
    private var diskBaseline: BackgroundSystemSnapshot?
    private let provider: BackgroundMetricsProviding
    private let uptime: () -> TimeInterval
    private var refreshing = false
    init(provider: BackgroundMetricsProviding = BackgroundMetricsClient(),
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.provider = provider; self.uptime = uptime
    }

    var storageVolumes: [StorageVolume] {
        guard let snapshot else { return [] }
        if let volumes = snapshot.storageVolumes { return volumes }
        // A service from the previous version can finish an in-flight request during an update.
        guard snapshot.diskCapacity != nil || snapshot.diskAvailable != nil else { return [] }
        return [.init(id: "legacy-home", url: FileManager.default.homeDirectoryForCurrentUser,
                      name: L10n.tr("用户目录所在卷"), isInternal: nil, isReadOnly: nil, format: nil,
                      space: .init(capacity: snapshot.diskCapacity, available: snapshot.diskAvailable))]
    }

    func diskActivity(for volume: StorageVolume) -> DiskIOActivity {
        guard error == nil, snapshot?.diskIOCounters?[volume.id] != nil else { return .unavailable }
        if let rate = diskRates[volume.id] { return .active(rate) }
        return .waiting
    }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true; defer { refreshing = false }
        do {
            let value = try await provider.fetch()
            guard !Task.isCancelled else { return }
            if snapshot?.workerPID != value.workerPID {
                MigrationLog.shared.write("background.monitor_connected", fields: ["workerPID": value.workerPID])
            }
            diskRates = value.diskIORates(since: diskBaseline); diskBaseline = value
            cpuUsage = value.cpuUsage(since: snapshot); snapshot = value; error = nil
            updateTrends(value)
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
            diskBaseline = nil; diskRates = [:]
            breakTrends()
        }
    }
    func observe() async {
        defer { diskBaseline = nil; diskRates = [:]; breakTrends() }
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
        }
    }

    private func updateTrends(_ value: BackgroundSystemSnapshot) {
        let counters = value.diskIOCounters ?? [:]
        let ids = Set(value.storageVolumes?.map(\.id) ?? Array(counters.keys))
        let now = counters.values.map(\.uptime).max() ?? uptime()
        var trends = diskTrends.filter { ids.contains($0.key) }
        for id in ids {
            var trend = trends[id] ?? DiskIOTrend()
            let counter = counters[id]
            let identity = counter.map { "\(value.workerPID):\($0.deviceID):\($0.deviceName)" }
            trend.record(diskRates[id], at: counter?.uptime ?? now, identity: identity)
            trends[id] = trend
        }
        diskTrends = trends
    }

    private func breakTrends() {
        let now = uptime()
        diskTrends = diskTrends.mapValues { value in
            var trend = value; trend.record(nil, at: now); return trend
        }
    }
}
