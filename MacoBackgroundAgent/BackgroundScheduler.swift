import Darwin
import Foundation

actor BackgroundScheduler {
    private let store: BackgroundScheduleStore
    private var state: BackgroundScheduleState
    private var running = Set<UUID>()
    private var storageError: String?
    private let log: OperationLog
    init(store: BackgroundScheduleStore) throws {
        self.store = store
        log = OperationLog(directory: store.directory.appendingPathComponent("Logs"))
        state = try store.load() // A corrupt file stops the agent; it is never silently replaced.
    }
    func snapshot() throws -> Data {
        if let storageError { throw NSError(domain: "Maco.BackgroundStorage", code: 1, userInfo: [NSLocalizedDescriptionKey: storageError]) }
        var response = state; response.runningTaskIDs = Array(running)
        return try JSONEncoder().encode(response)
    }
    func webSnapshot() throws -> Data {
        let value = try JSONDecoder().decode(BackgroundScheduleState.self, from: snapshot())
        return try WebJSON.encode(value)
    }
    func webEdit(_ id: UUID?, edit: WebAutomationEdit?) throws -> Data {
        guard storageError == nil else { throw WebManagementFailure(status: 503, message: "任务存储不可用。") }
        var jobs = state.jobs
        if let id {
            guard let index = jobs.firstIndex(where: { $0.id == id }), !running.contains(id) else { throw WebManagementFailure(status: 409, message: "任务不存在或正在运行。") }
            if let edit { jobs[index].name = edit.name; jobs[index].interval = edit.interval; jobs[index].enabled = edit.enabled }
            else { jobs.remove(at: index) }
        } else {
            guard let edit, let kind = edit.kind, kind != .networkProbe else { throw WebManagementFailure.invalid }
            jobs.append(.init(name: edit.name, kind: kind, interval: edit.interval, enabled: edit.enabled))
        }
        try replace(JSONEncoder().encode(jobs))
        return try webSnapshot()
    }
    func replace(_ data: Data) throws {
        guard data.count <= 128 * 1024 else { throw BackgroundTaskError.invalidConfiguration }
        let values = try JSONDecoder().decode([ScheduledBackgroundTask].self, from: data)
        var updated = state; try updated.replaceJobs(values, now: Date())
        try store.save(updated); state = updated; storageError = nil
        log.write("background.schedules_saved", fields: ["count": values.count])
    }
    func tick(now: Date = Date()) {
        guard storageError == nil else { return }
        var updated = state
        let jobs = updated.claimDue(at: now, excluding: running, limit: 2 - running.count)
        guard !jobs.isEmpty else { return }
        do { try store.save(updated); state = updated }
        catch { storageError = error.localizedDescription; return }
        for job in jobs { launch(job, trigger: .scheduled) }
    }
    func run(_ id: UUID) throws {
        guard storageError == nil, running.count < 2, !running.contains(id), let job = state.jobs.first(where: { $0.id == id }) else { throw BackgroundTaskError.invalidConfiguration }
        var updated = state
        if job.enabled { updated.nextRuns[id.uuidString] = Date().addingTimeInterval(job.interval) }
        try store.save(updated); state = updated
        launch(job, trigger: .manual)
    }
    private func launch(_ job: ScheduledBackgroundTask, trigger: BackgroundTaskTrigger) {
        running.insert(job.id)
        log.write("background.scheduled_started", fields: ["taskID": job.id.uuidString, "kind": job.kind.rawValue, "trigger": trigger.rawValue])
        Task.detached(priority: .utility) {
            let start = Date()
            var result = BackgroundTaskResult(taskID: job.id, trigger: trigger, started: start, finished: start, workerPID: getpid())
            do {
                switch job.kind {
                case .systemSnapshot, .diskSpace: result.snapshot = try SystemMetricsSampler.sample()
                case .chatGPTUsage, .openAIAPIBalance, .deepSeekBalance:
                    guard let kind = job.aiUsageKind else { throw BackgroundTaskError.invalidConfiguration }
                    let record = try await AIUsageHelperClient.refresh(kind)
                    result.aiUsageKind = kind
                    result.aiUsageUpdatedAt = record.snapshot?.updatedAt
                    if let error = record.error { throw error }
                case .networkProbe:
                    guard let network = job.network else { throw BackgroundTaskError.invalidConfiguration }
                    result.network = try await NetworkProbeExecutor.probe(network)
                }
            } catch { result.error = error.localizedDescription }
            result.finished = Date()
            await self.finished(result)
        }
    }
    private func finished(_ result: BackgroundTaskResult) {
        running.remove(result.taskID)
        log.write(result.error == nil ? "background.scheduled_completed" : "background.scheduled_failed",
                  fields: ["taskID": result.taskID.uuidString, "duration": result.finished.timeIntervalSince(result.started), "success": result.error == nil, "trigger": result.trigger?.rawValue ?? "unknown"])
        var updated = state; updated.finish(result)
        do { try store.save(updated); state = updated }
        catch { storageError = error.localizedDescription }
    }
}
