import AppKit
import Combine

@MainActor
final class OverviewViewModel: ObservableObject {
    @Published private(set) var overview: SystemOverview
    @Published private(set) var capacityHistory: [OverviewCapacitySample] = []
    @Published private(set) var historyNotice: String?
    @Published private(set) var updatedAt = Date()
    private let provider: SystemOverviewProviding
    private var history: OverviewCapacityHistory
    private let historyDirectory: URL?
    private var historyWritable = true
    private var volumeChanges: AnyCancellable?

    init(provider: SystemOverviewProviding = LocalSystemOverviewProvider(),
         workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter,
         historyDirectory: URL? = nil) {
        self.provider = provider
        self.historyDirectory = historyDirectory
        var loaded = OverviewCapacityHistory()
        if let historyDirectory {
            do {
                if let data = try SecurePrivateFile(directory: historyDirectory).read("capacity-v1.json", maximumBytes: 64 * 1024) {
                    loaded = try JSONDecoder().decode(OverviewCapacityHistory.self, from: data)
                    try loaded.validate()
                }
            } catch { loaded = OverviewCapacityHistory(); historyWritable = false; historyNotice = L10n.tr("空间历史无法读取，原文件已保留；当前容量不受影响。") }
        }
        self.history = loaded
        self.overview = provider.fetch()
        recordCapacity()
        volumeChanges = Publishers.Merge3(
            workspaceNotifications.publisher(for: NSWorkspace.didMountNotification),
            workspaceNotifications.publisher(for: NSWorkspace.didUnmountNotification),
            workspaceNotifications.publisher(for: NSWorkspace.didRenameVolumeNotification)
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        overview = provider.fetch()
        updatedAt = Date()
        recordCapacity()
    }

    func observeCapacity() async {
        while !Task.isCancelled {
            refresh()
            do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
        }
    }

    private func recordCapacity() {
        guard let volume = overview.volumes.first(where: { $0.isInternal == true }),
              let available = volume.space.available, available >= 0 else { capacityHistory = []; return }
        let changed = history.record(volumeID: volume.id, available: available, now: updatedAt)
        capacityHistory = history.samples
        guard changed, historyWritable, let historyDirectory else { return }
        do {
            try SecurePrivateFile(directory: historyDirectory).write(JSONEncoder().encode(history), to: "capacity-v1.json", maximumBytes: 64 * 1024)
        } catch { historyNotice = L10n.tr("空间历史保存失败，当前容量不受影响。") }
    }

    static func storageString(_ bytes: Int64?) -> String {
        guard let bytes, bytes >= 0 else { return L10n.tr("不可用") }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct OverviewCapacitySample: Codable, Equatable, Identifiable {
    let timestamp: Date
    var available: Int64
    var id: Date { timestamp }
}

/// At most one observed value per hour, bounded to seven days. Never interpolates missing history.
struct OverviewCapacityHistory: Codable, Equatable {
    var version = 1
    var volumeID: String?
    var samples: [OverviewCapacitySample] = []
    static var defaultDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Maco/Overview", isDirectory: true)
    }
    func validate() throws {
        guard version == 1, samples.count <= 168,
              samples.allSatisfy({ $0.available >= 0 && $0.timestamp.timeIntervalSince1970.isFinite }),
              Set(samples.map(\.timestamp)).count == samples.count,
              samples == samples.sorted(by: { $0.timestamp < $1.timestamp }) else { throw SecurityValidationFailure.invalid }
    }
    @discardableResult mutating func record(volumeID: String, available: Int64, now: Date) -> Bool {
        guard available >= 0, now.timeIntervalSince1970.isFinite else { return false }
        let previous = self
        if self.volumeID != volumeID { self.volumeID = volumeID; samples = [] }
        let bucket = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 3600) * 3600)
        samples.removeAll { $0.timestamp < bucket.addingTimeInterval(-167 * 3600) || $0.timestamp > bucket }
        if let index = samples.firstIndex(where: { $0.timestamp == bucket }) { samples[index].available = available }
        else { samples.append(.init(timestamp: bucket, available: available)) }
        samples = Array(samples.suffix(168))
        return previous != self
    }
}
