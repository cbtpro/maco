import Combine
import Foundation

struct WebFileJob: Encodable, Identifiable {
    var id = UUID()
    var ownerID: UUID
    var action: String
    var state = "checking"
    var createdAt = Date()
    var preparedAt: Date?
    var source: String?
    var destination: String?
    var bytes: Int64?
    var files: Int?
    var method: String?
    var notice = "执行时可能正常退出相关应用和开发服务；保留原路径链接。验证前不会删除需人工验证的内置原件。"
    var progress: MigrationWorkProgress?
    var resultID: UUID?
    var message: String?
    func canCommit(owner: UUID, now: Date = Date()) -> Bool {
        guard ownerID == owner, state == "ready", let preparedAt else { return false }
        return (0..<600).contains(now.timeIntervalSince(preparedAt))
    }
}

/// Native and Web tasks share MigrationRuntime.engine, journals, leases and authorization.
@MainActor
final class WebFileOperations: ObservableObject {
    static let shared = WebFileOperations()
    @Published private(set) var hasActiveJob = false
    private var jobs: [UUID: WebFileJob] = [:]
    private var drafts: [UUID: Draft] = [:]
    private var controls: [UUID: MigrationCancellation] = [:]
    private let discovery = MigrationApplicationController()
    private let authorization = MigrationAuthorizationStore()
    private enum Draft {
        case migration(MigrationPlan), restore(MigrationRecord), cleanup(MigrationRequest)
    }
    func perform(_ command: WebFileCommand) async throws -> Data {
        #if MACO_TEST_HOST
        throw WebManagementFailure(status: 503, message: "测试宿主不能访问真实文件。")
        #else
        guard let owner = command.ownerID else { throw WebManagementFailure.invalid }
        switch command.action {
        case .catalog: return try await catalog()
        case .history: return try WebJSON.encode(try await MigrationRuntime.engine.history().map(RecordSummary.init))
        case .jobs: return try WebJSON.encode(jobs.values.sorted { $0.createdAt > $1.createdAt })
        case .prepareMigration, .prepareRestore, .prepareCleanup:
            guard !hasActiveJob, !StorageMigrationViewModel.shared.isBusy,
                  !MigrationTaskWindowController.shared.hasSession else { throw WebManagementFailure(status: 409, message: "已有原生或 Web 磁盘任务，请先完成当前任务。") }
            let previous = jobs.values.filter { $0.state == "ready" && $0.ownerID == owner }
            for job in previous { drafts.removeValue(forKey: job.id); jobs[job.id]?.state = "expired" }
            prune()
            guard jobs.count < 100 else { throw WebManagementFailure(status: 409, message: "任务记录过多，请等待当前任务完成。") }
            let job = WebFileJob(ownerID: owner, action: command.action.rawValue)
            jobs[job.id] = job; hasActiveJob = true
            let control = MigrationCancellation(); controls[job.id] = control
            Task {
                defer { hasActiveJob = false; controls.removeValue(forKey: job.id) }
                do {
                    try await prepare(command, id: job.id, control: control)
                    try await Task.detached(priority: .utility) { try control.check() }.value
                    jobs[job.id]?.preparedAt = Date()
                    jobs[job.id]?.progress?.overallFraction = 1
                    jobs[job.id]?.state = "ready"
                } catch { fail(job.id, error) }
            }
            return try WebJSON.encode(job)
        case .commit:
            guard command.confirmed == true, let id = command.jobID, let job = jobs[id], job.canCommit(owner: owner), let draft = drafts[id],
                  !hasActiveJob, !StorageMigrationViewModel.shared.isBusy,
                  !MigrationTaskWindowController.shared.hasSession else { throw WebManagementFailure(status: 409, message: "方案已失效或任务忙碌，请重新检查并确认具体方案。") }
            drafts.removeValue(forKey: id) // one-use approval, before the first suspension point
            jobs[id]?.state = "running"; jobs[id]?.progress = nil; hasActiveJob = true
            let control = MigrationCancellation(); controls[id] = control
            MigrationLog.shared.write("web.file_plan_confirmed", fields: ["jobID": id.uuidString, "accessID": owner.uuidString, "action": job.action])
            Task {
                defer { hasActiveJob = false; controls.removeValue(forKey: id) }
                do {
                    let engine = MigrationRuntime.engine
                    switch draft {
                    case .migration(let plan):
                        let result: MigrationRecord
                        if plan.request.profile.usesVendorMigration { result = try await engine.backupDocker(plan, cancellation: control, progress: recordProgress(id)) }
                        else { result = try await engine.migrate(plan, cancellation: control, progress: recordProgress(id)) }
                        finish(id, result: result)
                    case .restore(let record):
                        finish(id, result: try await engine.restore(record, cancellation: control, progress: recordProgress(id)))
                    case .cleanup(let request):
                        try await engine.clearRebuildableCache(request, cancellation: control, progress: progress(id))
                        jobs[id]?.state = "completed"; jobs[id]?.message = "可重建缓存清理完成。"
                    }
                    StorageMigrationViewModel.shared.scan(forceCapacityRefresh: false)
                    StorageMigrationViewModel.shared.refreshHistory()
                } catch { fail(id, error) }
            }
            return try WebJSON.encode(jobs[id]!)
        case .pause, .resume, .cancel:
            guard let id = command.jobID, let job = jobs[id], job.ownerID == owner,
                  let control = controls[id] else { throw WebManagementFailure(status: 409, message: "任务不存在或已结束。") }
            if command.action == .cancel { control.cancel(); jobs[id]?.message = "已请求安全取消，等待当前步骤结束。" }
            else { control.setPaused(command.action == .pause); jobs[id]?.state = command.action == .pause ? "paused" : (drafts[id] == nil ? "running" : "checking") }
            return try WebJSON.encode(jobs[id]!)
        }
        #endif
    }
    private func catalog() async throws -> Data {
        let automatic = try await discovery.scan()
        let all = try MigrationCustomItemStore().merge(automatic)
        let history = try await MigrationRuntime.engine.history()
        let values = MigrationCandidateGrouping.projects(all, records: history)
        let capacities = MigrationCapacityCache().load()
        func displayBytes(_ candidate: MigrationCandidate) -> Int64? {
            if let value = capacities[candidate.id], value.path == candidate.resolvedDataPath { return value.bytes }
            return history.first { $0.source.path == candidate.sourcePath && $0.phase == .completed }?.sourceBytes ?? candidate.estimatedBytes
        }
        struct Candidate: Encodable { let id: String; let name: String; let path: String; let state: String; let bytes: Int64?; let cleanable: Bool }
        struct Disk: Encodable { let id: String; let name: String; let path: String; let available: Int64; let format: String; let supported: Bool }
        struct Command: Encodable { let id: String; let name: String; let command: String; let directories: String; let programs: String; let caution: String }
        struct Catalog: Encodable { let candidates: [Candidate]; let disks: [Disk]; let cleanupCommands: [Command]; let notice: String? }
        let commandCatalog = try CleanupCSVRepository().load("commands", decode: CleanupCSVCodec.commands)
        return try WebJSON.encode(Catalog(candidates: values.map { .init(id: $0.id, name: $0.title, path: $0.sourcePath, state: $0.state.rawValue, bytes: displayBytes($0), cleanable: $0.profile.rebuildableCachePaths != nil) },
            disks: MigrationDiskDiscovery().disks().map { .init(id: $0.id, name: $0.name, path: $0.path, available: $0.available, format: $0.fileSystem, supported: $0.supportsMigration) },
            cleanupCommands: commandCatalog.value.map { .init(id: $0.id, name: $0.title, command: $0.command, directories: $0.directories, programs: $0.programs, caution: $0.caution) }, notice: commandCatalog.notice))
    }
    private func prepare(_ command: WebFileCommand, id: UUID, control: MigrationCancellation) async throws {
        if command.action == .prepareRestore {
            guard let item = command.itemID, let uuid = UUID(uuidString: item),
                  let record = try await MigrationRuntime.engine.history().first(where: { $0.id == uuid }) else { throw WebManagementFailure.invalid }
            let plan = try await MigrationRuntime.engine.inspectRestore(record, cancellation: control, stopApplications: false, progress: recordProgress(id))
            jobs[id]?.source = record.destination.path; jobs[id]?.destination = record.source.path
            jobs[id]?.bytes = plan.bytes; jobs[id]?.files = plan.files
            jobs[id]?.notice = "恢复到内置原始位置，执行时正常停止相关应用；需要足够的内置磁盘空间。"
            drafts[id] = .restore(record); return
        }
        let values = try MigrationCustomItemStore().merge(try await discovery.scan())
        guard let candidate = values.first(where: { $0.id == command.itemID }), candidate.state == .ready else { throw WebManagementFailure(status: 409, message: "项目已变化或不在内置盘，请重新扫描。") }
        let source = URL(fileURLWithPath: candidate.sourcePath)
        guard let parent = authorization.existing(source.deletingLastPathComponent()) else { throw WebManagementFailure(status: 409, message: "来源目录尚未授权，请在 Maco 磁盘管理中授权内置磁盘后重试。") }
        let application = MigrationApplication(name: candidate.application.name, bundleIdentifier: candidate.application.bundleIdentifier, path: candidate.application.path)
        jobs[id]?.source = source.path
        if command.action == .prepareCleanup {
            guard candidate.profile.rebuildableCachePaths != nil else { throw WebManagementFailure(status: 409, message: "此项目不是可自动清理的可重建缓存。") }
            drafts[id] = .cleanup(.init(application: application, sourceParent: parent, directoryName: source.lastPathComponent, targetRoot: parent, profile: candidate.profile))
            jobs[id]?.bytes = candidate.estimatedBytes
            jobs[id]?.notice = "永久清理此项目支持的可重建缓存，优先使用工具清理命令；可能停止相关任务，后续使用需要重新下载。不会运行网页传入的任意命令。"
            return
        }
        guard let disk = MigrationDiskDiscovery().disks().first(where: { $0.id == command.targetID && $0.supportsMigration }),
              let target = authorization.existing(URL(fileURLWithPath: disk.path)) else { throw WebManagementFailure(status: 409, message: "目标磁盘不存在、不是苹果格式或尚未授权，请在 Maco 中检查。") }
        guard let method = command.method.flatMap(MigrationTransferMethod.init(rawValue:)) else { throw WebManagementFailure.invalid }
        let request = MigrationRequest(application: application, sourceParent: parent, directoryName: source.lastPathComponent, targetRoot: target, profile: candidate.profile, transferMethod: method)
        let plan = try await MigrationRuntime.engine.prepare(request, cancellation: control, progress: progress(id))
        jobs[id]?.destination = disk.path + "/Maco-Migrations/<transaction UUID>/data"
        jobs[id]?.bytes = plan.bytes; jobs[id]?.files = plan.fileCount; jobs[id]?.method = method.rawValue
        drafts[id] = .migration(plan)
    }
    private func progress(_ id: UUID) -> (MigrationWorkProgress) -> Void {
        { [weak self] value in Task { @MainActor in self?.jobs[id]?.progress = value } }
    }
    private func recordProgress(_ id: UUID) -> MigrationEngine.Progress {
        { [weak self] record in Task { @MainActor in self?.jobs[id]?.progress = record.workProgress; self?.jobs[id]?.resultID = record.id } }
    }
    private func finish(_ id: UUID, result: MigrationRecord) {
        jobs[id]?.state = result.phase.isFinished ? "completed" : "attention"
        jobs[id]?.resultID = result.id; jobs[id]?.message = result.message ?? result.phase.title
        jobs[id]?.destination = result.destination.path; jobs[id]?.progress = result.workProgress
    }
    private func fail(_ id: UUID, _ error: Error) {
        jobs[id]?.state = error is CancellationError ? "cancelled" : "failed"
        jobs[id]?.message = error is CancellationError ? "操作已安全取消，请检查历史任务。" : error.localizedDescription
        drafts.removeValue(forKey: id)
        MigrationLog.shared.write("web.file_job_failed", fields: ["jobID": id.uuidString, "message": jobs[id]?.message ?? ""])
    }
    private func prune() {
        for job in jobs.values where job.state == "ready" && !job.canCommit(owner: job.ownerID) { drafts.removeValue(forKey: job.id); jobs[job.id]?.state = "expired" }
        for job in jobs.values.sorted(by: { $0.createdAt < $1.createdAt }) where jobs.count >= 80 && !["checking", "running", "paused"].contains(job.state) { jobs.removeValue(forKey: job.id); drafts.removeValue(forKey: job.id) }
    }
    private struct RecordSummary: Encodable {
        let id: UUID; let name: String; let source: String; let destination: String; let phase: String
        let bytes: Int64?; let originalRemoved: Bool; let message: String?
        init(_ record: MigrationRecord) { id = record.id; name = record.request.profile == .generic ? record.request.application.name : L10n.tr(record.request.profile.titleKey); source = record.source.path; destination = record.destination.path; phase = record.phase.rawValue; bytes = record.sourceBytes; originalRemoved = record.originalRemoved; message = record.message }
    }
}
