import Combine
import Darwin
import Foundation

struct BackgroundMigrationTaskSnapshot {
    var tasks: [BackgroundMigrationTask]
    var issues: [String]
}

struct BackgroundMigrationTaskReader {
    let journal: MigrationJournal
    let logs: OperationLogReader
    init(journal: MigrationJournal = .init(), logURL: URL = OperationLog.shared.url) {
        self.journal = journal; logs = .init(url: logURL)
    }
    func read() throws -> BackgroundMigrationTaskSnapshot {
        let records = try journal.records()
        let log = try logs.read()
        let now = Date()
        var grouped: [UUID: [OperationLogEntry]] = [:]
        for entry in log.entries {
            guard let data = entry.raw.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = object["id"] as? String, let id = UUID(uuidString: text) else { continue }
            grouped[id, default: []].append(entry)
        }
        let tasks = records.map { record in
            BackgroundMigrationTask(record: record, entries: grouped[record.id] ?? [], now: now, processAlive: { pid in
                guard pid > 0, pid <= Int(Int32.max) else { return false }
                // Signal 0 only checks existence. EPERM still means the process exists.
                return kill(Int32(pid), 0) == 0 || errno == EPERM
            })
        }.sorted {
            if $0.record.phase.isFinished != $1.record.phase.isFinished { return !$0.record.phase.isFinished }
            return $0.record.createdAt > $1.record.createdAt
        }
        return .init(tasks: tasks, issues: log.issues)
    }
}

@MainActor
final class BackgroundMigrationTasksViewModel: ObservableObject {
    @Published private(set) var tasks: [BackgroundMigrationTask] = []
    @Published private(set) var issues: [String] = []
    @Published private(set) var updatedAt: Date?
    @Published private(set) var loading = false
    @Published var selectedID: UUID?
    @Published var onlyUnfinished = false
    private let reader: BackgroundMigrationTaskReader
    init(reader: BackgroundMigrationTaskReader = .init()) { self.reader = reader }
    var rows: [BackgroundMigrationTask] { tasks.filter { !onlyUnfinished || !$0.record.phase.isFinished } }
    var selected: BackgroundMigrationTask? { rows.first { $0.id == selectedID } ?? rows.first }

    func selectVisibleRow() {
        if !rows.contains(where: { $0.id == selectedID }) { selectedID = rows.first?.id }
    }
    func refresh() async {
        guard !loading else { return }
        loading = true; defer { loading = false }
        let reader = reader
        do {
            let result = try await Task.detached(priority: .utility) { try reader.read() }.value
            guard !Task.isCancelled else { return }
            tasks = result.tasks; issues = result.issues; updatedAt = Date()
            selectVisibleRow()
        } catch { issues = [error.localizedDescription]; tasks = tasks.map { $0.unavailable() } }
    }
    func observe() async {
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
        }
    }
}
