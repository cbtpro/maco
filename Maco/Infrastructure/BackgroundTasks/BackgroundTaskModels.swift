import Foundation

struct BackgroundSystemSnapshot: Codable, Equatable {
    var timestamp: Date
    var workerPID: Int32
    var cpuTicks: [UInt32]
    var physicalMemory: UInt64
    var activeMemory: UInt64
    var diskCapacity: Int64?
    var diskAvailable: Int64?
    var loadAverage: Double
    // Optional so snapshots saved by older background services remain readable.
    var storageVolumes: [StorageVolume]? = nil
    var diskIOCounters: [String: DiskIOCounter]? = nil

    func diskIORates(since previous: Self?) -> [String: DiskIORate] {
        guard let previous, workerPID == previous.workerPID,
              let current = diskIOCounters, let before = previous.diskIOCounters else { return [:] }
        return current.reduce(into: [:]) { result, pair in
            if let baseline = before[pair.key], let rate = DiskIORate(current: pair.value, previous: baseline) {
                result[pair.key] = rate
            }
        }
    }

    func cpuUsage(since previous: Self?) -> Double? {
        guard let previous, cpuTicks.count == 4, previous.cpuTicks.count == 4 else { return nil }
        let delta = zip(cpuTicks, previous.cpuTicks).map { UInt64($0 &- $1) }
        let total = delta.reduce(0, +)
        guard total > 0 else { return nil }
        return min(1, max(0, Double(total - delta[2]) / Double(total)))
    }
}

struct BackgroundNetworkRequest: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable { case host, http, dns, tcp }
    var kind: Kind
    var address: String
    func validate() throws {
        guard !address.isEmpty, address.utf8.count <= 2048,
              address.rangeOfCharacter(from: .controlCharacters) == nil, !address.hasPrefix("-") else { throw BackgroundTaskError.invalidConfiguration }
    }
}
struct BackgroundNetworkResult: Codable, Equatable {
    var online: Bool
    var latency: Double?
    var error: String? = nil
}

struct ScheduledBackgroundTask: Identifiable, Codable, Equatable {
    enum Kind: String, Codable, CaseIterable { case systemSnapshot, diskSpace, networkProbe, chatGPTUsage, openAIAPIBalance, deepSeekBalance }
    var aiUsageKind: AIUsageKind? {
        switch kind {
        case .chatGPTUsage: return .subscription
        case .openAIAPIBalance: return .openAIAPI
        case .deepSeekBalance: return .deepSeek
        default: return nil
        }
    }
    var id = UUID()
    var name: String
    var kind: Kind
    var interval: TimeInterval
    var enabled = false
    var network: BackgroundNetworkRequest?
    func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.utf8.count <= 160,
              interval.isFinite, (60...86400).contains(interval) else { throw BackgroundTaskError.invalidConfiguration }
        if kind == .networkProbe { guard let network else { throw BackgroundTaskError.invalidConfiguration }; try network.validate() }
    }
}
enum BackgroundTaskTrigger: String, Codable { case manual, scheduled }
struct BackgroundTaskResult: Identifiable, Codable, Equatable {
    var id = UUID()
    var taskID: UUID
    var trigger: BackgroundTaskTrigger?
    var started: Date
    var finished: Date
    var workerPID: Int32
    var snapshot: BackgroundSystemSnapshot?
    var network: BackgroundNetworkResult?
    var error: String?
    var aiUsageKind: AIUsageKind? = nil
    var aiUsageUpdatedAt: Date? = nil
}
struct BackgroundScheduleState: Codable, Equatable {
    var version = 1
    var jobs: [ScheduledBackgroundTask] = []
    var nextRuns: [String: Date] = [:]
    var results: [BackgroundTaskResult] = []
    var runningTaskIDs: [UUID]? = nil

    func validate() throws {
        guard version == 1, jobs.count <= 32, Set(jobs.map(\.id)).count == jobs.count,
              results.count <= 100 else { throw BackgroundTaskError.invalidConfiguration }
        try jobs.forEach { try $0.validate() }
    }
    mutating func replaceJobs(_ values: [ScheduledBackgroundTask], now: Date) throws {
        var checked = self; checked.jobs = values; try checked.validate()
        let previous = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0) })
        nextRuns = nextRuns.filter { key, _ in values.contains { $0.id.uuidString == key && $0.enabled } }
        for value in values where value.enabled {
            if previous[value.id] != value || nextRuns[value.id.uuidString] == nil {
                nextRuns[value.id.uuidString] = now.addingTimeInterval(value.interval)
            }
        }
        jobs = values
    }
    mutating func claimDue(at now: Date, excluding running: Set<UUID>, limit: Int) -> [ScheduledBackgroundTask] {
        let due = jobs.filter { $0.enabled && !running.contains($0.id) && (nextRuns[$0.id.uuidString] ?? .distantPast) <= now }
            .sorted { (nextRuns[$0.id.uuidString] ?? .distantPast) < (nextRuns[$1.id.uuidString] ?? .distantPast) }
        let claimed = Array(due.prefix(max(0, limit)))
        for job in claimed { nextRuns[job.id.uuidString] = now.addingTimeInterval(job.interval) }
        return claimed
    }
    mutating func finish(_ result: BackgroundTaskResult) {
        results.insert(result, at: 0); results = Array(results.prefix(100))
    }
}
struct BackgroundTaskError: LocalizedError {
    var errorDescription: String? { "后台任务配置无效，请检查任务类型、时间间隔与目标。" }
    static let invalidConfiguration = BackgroundTaskError()
}

enum BackgroundSharedLocation {
    static var directory: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "MacoBackgroundGroupIdentifier") as? String,
              let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return url.appendingPathComponent("BackgroundTasks")
    }
}
