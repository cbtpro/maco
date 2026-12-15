import Foundation

struct MigrationCapacitySnapshot: Codable, Equatable {
    let path: String
    let bytes: Int64
    let files: Int
    let date: Date
}

struct MigrationCapacityState: Equatable {
    var snapshot: MigrationCapacitySnapshot?
    var bytes: Int64 = 0
    var files = 0
    var phase = "等待统计"
    var error: String?

    func value(for candidate: MigrationCandidate) -> Int64? {
        if let snapshot, snapshot.path == candidate.resolvedDataPath { return snapshot.bytes }
        if phase == "已更新", !candidate.estimateIsPartial { return candidate.estimatedBytes }
        let partial = max(bytes, candidate.estimatedBytes ?? 0)
        return partial > 0 ? partial : nil
    }
}

@MainActor
protocol MigrationCapacityReading {
    func measure(_ candidate: MigrationCandidate, cancellation: MigrationCancellation,
                 progress: @escaping (Int64, Int) -> Void, waiting: @escaping (Bool) -> Void) async throws -> MigrationCapacitySnapshot
}

@MainActor
struct MigrationCapacityReader: MigrationCapacityReading {
    func measure(_ candidate: MigrationCandidate, cancellation: MigrationCancellation,
                 progress: @escaping (Int64, Int) -> Void, waiting: @escaping (Bool) -> Void) async throws -> MigrationCapacitySnapshot {
        let budget = MigrationWorkBudget(cancel: cancellation.check)
        budget.control = cancellation; budget.waiting = waiting
        var result: MigrationBackgroundJobStatus?
        _ = try await MigrationBackgroundWorker.run(.measureCandidate, target: .init(path: candidate.sourcePath, bookmark: nil),
            budget: budget, progress: progress, completed: { result = $0 }, check: cancellation.check, candidate: candidate)
        guard let result else { throw MigrationFailure("统计未返回有效数据。") }
        return .init(path: candidate.resolvedDataPath, bytes: result.bytes, files: result.files, date: Date())
    }
}

/// Only full measurements are persisted. They are display hints, never migration safety checks.
@MainActor
final class MigrationCapacityCache {
    private let defaults: UserDefaults
    private let key = "migration_capacity_v1"
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    func load() -> [String: MigrationCapacitySnapshot] {
        guard let data = defaults.data(forKey: key), data.count < 256 * 1024,
              let values = try? JSONDecoder().decode([String: MigrationCapacitySnapshot].self, from: data) else { return [:] }
        return values.filter { $0.value.bytes >= 0 && $0.value.files >= 0 }
    }
    func save(_ values: [String: MigrationCapacityState]) {
        let snapshots = values.compactMapValues(\.snapshot)
        if let data = try? JSONEncoder().encode(snapshots) { defaults.set(data, forKey: key) }
    }
}
