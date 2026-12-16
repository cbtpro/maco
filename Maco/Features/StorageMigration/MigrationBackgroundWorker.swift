import Foundation

struct MigrationBackgroundJob: Codable {
    enum Operation: String, Codable { case benchmark, removeArchives, check, measure, measureCandidate, clearCache, stopSDKADB, pack, backup, data, copyBackup, copyData, restore, syncBackup, syncData, syncRestore, removeOriginal }
    let operation: Operation
    let target: MigrationLocation
    let record: MigrationRecord?
    var candidate: MigrationCandidate? = nil
}

struct MigrationBackgroundJobStatus: Codable {
    var workerPID: Int32? = nil
    var done = false
    var bytes: Int64 = 0
    var files = 0
    var result: Int64 = 0
    var error: String?
    var ignoredMetadataCount: Int?
    var waitingForResources: Bool?
    var performanceReport: SystemPerformanceReport?
    var performanceStage: String?
    var cacheEvents: [MigrationCacheEvent]?
    var transferActivity: MigrationTransferActivity?
}

enum MigrationBackgroundWorker {
    static func run(_ operation: MigrationBackgroundJob.Operation, target: MigrationLocation, record: MigrationRecord? = nil,
                    budget: MigrationWorkBudget, progress: @escaping (Int64, Int) -> Void = { _, _ in },
                    completed: (MigrationBackgroundJobStatus) -> Void = { _ in },
                    event: (MigrationCacheEvent) -> Void = { _ in },
                    activity: @escaping (MigrationTransferActivity) -> Void = { _ in },
                    check: @escaping () throws -> Void, candidate: MigrationCandidate? = nil, performanceStage: (String) -> Void = { _ in }) async throws -> Int64 {
        #if MACO_TEST_HOST
        if operation == .check {
            try MigrationArchiveTransfer.checkComponent(target: target, budget: budget, check: check)
            return 0
        }
        guard operation != .stopSDKADB else { throw MigrationFailure("测试宿主不能控制真实应用。") }
        guard let record else { throw MigrationFailure("后台任务参数无效。") }
        if operation == .benchmark {
            let report = try SystemPerformanceProbe.run(sourceDirectory: record.request.sourceParent.url, targetDirectory: record.request.targetRoot.url,
                sourceID: record.sourceVolumeID, targetID: record.targetVolumeID, check: check, progress: performanceStage)
            completed(.init(done: true, performanceReport: report)); return 0
        }
        if operation == .removeArchives { return try MigrationArchiveTransfer.cleanupFailed(record, check: check) }
        if operation == .clearCache {
            // Tests only operate on temporary fixtures, never discover or invoke the user's tools.
            try MigrationCacheCleaner.clean(record.request, tools: .init(), budget: budget,
                execute: { _ in throw MigrationFailure("测试宿主不能控制真实应用。") }, progress: progress, event: event, check: check)
            return 0
        }
        if operation == .measure {
            let measured = try MigrationManifest.measure(record.source, requireReadableFiles: true, budget: budget, progress: progress, check: check)
            completed(.init(done: true, bytes: measured.bytes, files: measured.fileCount, result: measured.allocatedBytes, ignoredMetadataCount: measured.ignoredMetadataCount))
            return measured.allocatedBytes
        }
        if [.copyBackup, .copyData, .data, .restore].contains(operation) {
            let source = operation == .copyBackup ? record.source : ([.copyData, .data].contains(operation) ? record.backup : record.destination)
            let destination = operation == .copyBackup ? record.backup : ([.copyData, .data].contains(operation) ? record.destination : record.restoreStaging)
            let manifest = try MigrationManifest.inventory(source, record: record, budget: budget, check: check)
            try MigrationFileCopier.copy(source, to: destination, manifest: manifest, budget: budget, resume: record.isResuming == true, preferClones: [.copyData, .data].contains(operation), activity: activity, progress: progress, check: check)
            return 0
        }
        if [.syncBackup, .syncData, .syncRestore].contains(operation) {
            try MigrationDurability.backgroundTree(operation, record: record, budget: budget, progress: progress, check: check)
            return 0
        }
        if operation == .removeOriginal {
            guard record.phase == .completed, record.originalCleanupStarted == true else { throw MigrationFailure("后台任务参数无效。") }
            try MigrationFileCopier.removeOriginal(record.original, budget: budget, progress: progress)
            return 0
        }
        if operation == .pack {
            let manifest = try MigrationManifest.inventory(record.source, record: record, budget: budget, check: check)
            return try MigrationArchiveTransfer.pack(record.source, record: record, manifest: manifest, budget: budget, activity: activity, progress: progress, check: check)
        }
        try MigrationArchiveTransfer.extract(record, to: operation == .backup ? record.backup : record.destination, budget: budget, activity: activity, progress: progress, check: check)
        return 0
        #else
        let connection = NSXPCConnection(serviceName: Bundle.main.bundleIdentifier! + ".migration-helper")
        connection.remoteObjectInterface = NSXPCInterface(with: MacoHelperXPC.self)
        connection.resume()
        defer { connection.invalidate() }
        try await SandboxDirectoryGrantClient.authorize(connection, additional: [target] + (record.map { [$0.request.sourceParent, $0.request.targetRoot] + ($0.externalSDK.map { [$0] } ?? []) } ?? []) + (candidate?.authorizedParent.map { [$0] } ?? []))
        let data = try JSONEncoder().encode(MigrationBackgroundJob(operation: operation, target: target, record: record, candidate: candidate))
        let error: String? = try await rpc(connection) { $0.startBackgroundJob(data, reply: $1) }
        if let error { throw MigrationFailure(message: error) }
        let pauseObserver = budget.control?.observePause { value in
            (connection.remoteObjectProxy as? MacoHelperXPC)?.setBackgroundJobPaused(value)
        }
        defer { if let pauseObserver { budget.control?.removePauseObserver(pauseObserver) } }
        do {
            var loggedWorker = false
            var lastWaiting = false
            var eventCount = 0
            var lastPerformanceStage: String?
            while true {
                // The signed worker enforces CPU/I/O and combined memory budgets. Polling must
                // not charge unrelated main-app rendering CPU against the worker's budget.
                try check()
                let data: Data? = try await rpc(connection) { $0.backgroundJobStatus(reply: $1) }
                guard let data else { throw MigrationFailure("后台辅助进程未返回状态。") }
                let state = try JSONDecoder().decode(MigrationBackgroundJobStatus.self, from: data)
                if !loggedWorker, let pid = state.workerPID {
                    MigrationLog.shared.write("background.started", fields: ["operation": operation.rawValue, "workerPID": pid])
                    loggedWorker = true
                }
                if let stage = state.performanceStage, stage != lastPerformanceStage {
                    lastPerformanceStage = stage; performanceStage(stage)
                }
                if let events = state.cacheEvents {
                    for value in events.dropFirst(eventCount) { event(value) }
                    eventCount = events.count
                }
                let waiting = state.waitingForResources == true
                if waiting != lastWaiting { lastWaiting = waiting; budget.waiting(waiting) }
                if let detail = state.transferActivity { activity(detail) }
                progress(state.bytes, state.files)
                if let error = state.error { throw MigrationFailure(message: error) }
                if state.done {
                    MigrationLog.shared.write("background.completed", fields: ["operation": operation.rawValue, "bytes": state.bytes, "files": state.files])
                    completed(state); return state.result
                }
                try await Task.sleep(nanoseconds: 500_000_000)
            }
        } catch {
            (connection.remoteObjectProxy as? MacoHelperXPC)?.cancelBackgroundJob()
            throw error
        }
        #endif
    }

    #if !MACO_TEST_HOST
    private static func rpc<T>(_ connection: NSXPCConnection, _ invoke: @escaping (MacoHelperXPC, @escaping (T) -> Void) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let once = ArchiveReplyOnce<T>(continuation)
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ once.finish(.failure($0)) }) as? MacoHelperXPC else {
                once.finish(.failure(MigrationFailure("无法连接后台辅助进程。"))); return
            }
            invoke(proxy) { once.finish(.success($0)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { once.finish(.failure(MigrationFailure("后台辅助进程响应超时。"))) }
        }
    }
    #endif
}

private final class ArchiveReplyOnce<T> {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }
    func finish(_ result: Result<T, Error>) {
        lock.lock(); let current = continuation; continuation = nil; lock.unlock()
        current?.resume(with: result)
    }
}
