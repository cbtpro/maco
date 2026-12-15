import Foundation
import Darwin

actor MigrationEngine {
    typealias Progress = (MigrationRecord) -> Void
    private let manager = FileManager.default
    private let home: URL
    private let volumes: VolumeInspecting
    private let access: DirectoryAccessProviding
    private let directories: DirectoryOperating
    private let journal: MigrationJournal
    private let redirector: MigrationPathRedirecting
    private let applications: MigrationApplicationControlling
    private var busy = false
    private var verificationSession: MigrationVerificationSession?
    private let budgetFactory: ((MigrationCancellation) -> MigrationWorkBudget)?
    // Injection permits deterministic disk-failure tests; production always performs real file operations.
    private let sourceAllowed: (URL) -> Bool
    private let checkpoint: (MigrationRecord.Phase) throws -> Void

    init(home: URL = MigrationCatalog.home, volumes: VolumeInspecting = LocalMigrationVolumes(), access: DirectoryAccessProviding = SecurityScopedMigrationAccess(),
         journal: MigrationJournal = MigrationJournal(), applications: MigrationApplicationControlling,
         redirector: MigrationPathRedirecting = SymbolicLinkMigrationRedirector(),
         directories: DirectoryOperating = LocalDirectoryOperations(),
         sourceAllowed: @escaping (URL) -> Bool = MigrationEngine.defaultSourceAllowed,
         checkpoint: @escaping (MigrationRecord.Phase) throws -> Void = { _ in },
         budgetFactory: ((MigrationCancellation) -> MigrationWorkBudget)? = nil) {
        self.home = home; self.volumes = volumes; self.access = access; self.directories = directories; self.journal = journal
        self.applications = applications; self.redirector = redirector; self.checkpoint = checkpoint; self.sourceAllowed = sourceAllowed
        self.budgetFactory = budgetFactory
    }

    private func makeBudget(_ cancellation: MigrationCancellation, policy: MigrationExecutionPolicy? = nil) -> MigrationWorkBudget {
        budgetFactory?(cancellation) ?? MigrationWorkBudget(limits: policy?.limits ?? .balanced, cancel: cancellation.check)
    }

    func assessPerformance(_ plan: MigrationPlan, cancellation: MigrationCancellation,
                           progress: @escaping (String) -> Void = { _ in }) async throws -> SystemPerformanceReport {
        guard !busy else { throw MigrationFailure("已有迁移任务正在运行。") }
        busy = true; defer { busy = false }
        let lease = try MigrationOperationLease.acquire(); defer { withExtendedLifetime(lease) {} }
        let sourceAccess = try access.access(plan.request.sourceParent); defer { sourceAccess() }
        let targetAccess = try access.access(plan.request.targetRoot); defer { targetAccess() }
        let source = try volumes.volume(at: plan.request.sourceParent.url)
        let target = try volumes.volume(at: plan.request.targetRoot.url)
        guard source.id == plan.sourceVolumeID, target.id == plan.targetVolumeID,
              source.isInternal, source.isLocal, !source.isReadOnly, target.isAppleFormat, !target.isInternal, target.isLocal, !target.isReadOnly else {
            throw MigrationFailure("来源或目标磁盘已变化，请返回第一步重新检查。")
        }
        try lease.lockDisk(plan.request.targetRoot.url)
        let budget = makeBudget(cancellation); budget.control = cancellation
        let record = MigrationRecord(id: UUID(), request: plan.request, sourceVolumeID: source.id, targetVolumeID: target.id, createdAt: Date(), phase: .preparing)
        var report: SystemPerformanceReport?
        MigrationLog.shared.write("performance.started", fields: ["sourceVolume": source.id, "targetVolume": target.id])
        _ = try await MigrationBackgroundWorker.run(.benchmark, target: plan.request.targetRoot, record: record, budget: budget,
            completed: { report = $0.performanceReport }, check: cancellation.check, performanceStage: progress)
        guard let report, report.reusable(sourceID: source.id, targetID: target.id) else { throw MigrationFailure("性能测试未返回有效数据，保留默认策略。") }
        MigrationLog.shared.write("performance.completed", fields: ["workers": report.testedWorkers, "sourceRead": report.source.readBytesPerSecond,
            "targetWrite": report.target.writeBytesPerSecond, "memoryBandwidth": report.memoryCopyBytesPerSecond])
        return report
    }

    func history() throws -> [MigrationRecord] { try journal.records() }
    /// Fail closed: recycle only failed transactions; keep live destinations and staged originals.
    func cleanFailedResidue(_ value: MigrationRecord,
                            recycle: (URL) throws -> Void = { url in try FileManager.default.trashItem(at: url, resultingItemURL: nil) }) throws -> Bool {
        guard !busy else { throw MigrationFailure("已有迁移任务正在运行。") }
        busy = true; defer { busy = false }
        let record = try latest(value)
        guard record.phase == .rolledBack, !record.originalRemoved, record.externalSDK == nil else { return false }
        let lease = try MigrationOperationLease.acquire(); defer { withExtendedLifetime(lease) {} }
        let history = try journal.records()
        let successor = history.first {
            $0.id != record.id && $0.phase == .completed && $0.originalRemoved &&
            $0.targetVolumeID == record.targetVolumeID &&
            (record.source.path == $0.source.path || record.source.path.hasPrefix($0.source.path + "/"))
        }
        // Child-directory bookmarks can become stale after their parent was migrated.
        // Reuse the later verified task's existing grant, never grant new access implicitly.
        let sourceAccess = try access.access(successor?.request.sourceParent ?? record.request.sourceParent); defer { sourceAccess() }
        let targetAccess = try access.access(successor?.request.targetRoot ?? record.request.targetRoot); defer { targetAccess() }
        try lease.lockDisk(record.request.targetRoot.url)
        let target = try volumes.volume(at: record.request.targetRoot.url)
        guard target.id == record.targetVolumeID, target.isAppleFormat else { throw MigrationFailure("目录位置或授权已变化，请重新选择目录。") }
        var source = stat(), staged = stat()
        guard lstat(record.source.path, &source) == 0, source.st_uid == geteuid() else { return false }
        if source.st_mode & S_IFMT == S_IFLNK || record.source.resolvingSymlinksInPath().path != record.source.path {
            let resolved = record.source.resolvingSymlinksInPath()
            guard let successor else { return false }
            let relative = String(record.source.path.dropFirst(successor.source.path.count))
            let expected = URL(fileURLWithPath: successor.destination.path + relative, isDirectory: true).standardizedFileURL
            guard expected == resolved, !expected.path.hasPrefix(record.transaction.path + "/"),
                  lstat(resolved.path, &source) == 0, source.st_mode & S_IFMT == S_IFDIR,
                  source.st_uid == geteuid() else { return false }
        } else {
            guard source.st_mode & S_IFMT == S_IFDIR else { return false }
        }
        // A retained original or restore staging can contain unique recovery data.
        for url in [record.original, record.restoreStaging] {
            if lstat(url.path, &staged) == 0 { return false }
            guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        var transaction = stat()
        if lstat(record.transaction.path, &transaction) == 0 {
            guard transaction.st_mode & S_IFMT == S_IFDIR, transaction.st_uid == geteuid(),
                  record.transaction.resolvingSymlinksInPath().path == record.transaction.path else { return false }
            let allowed: Set<String> = [".DS_Store", "archives", "backup", "data", "manifests"]
            let names = try manager.contentsOfDirectory(atPath: record.transaction.path)
            guard names.allSatisfy({ allowed.contains($0) }) else { return false }
            // Recycle atomically. If Trash fails, retain both the data and its recovery record.
            try recycle(record.transaction)
        } else if errno != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try journal.archiveFailure(record)
        _ = try MigrationDirectoryMap.write(records: journal.records(), target: record.request.targetRoot.url)
        MigrationLog.shared.write("residue.recycled", fields: ["id": record.id.uuidString, "source": record.source.path])
        return true
    }

    func recycleEmptyUntrackedTransactions(_ location: MigrationLocation) throws -> Int {
        guard !busy else { throw MigrationFailure("已有迁移任务正在运行。") }
        busy = true; defer { busy = false }
        let lease = try MigrationOperationLease.acquire(); defer { withExtendedLifetime(lease) {} }
        let release = try access.access(location); defer { release() }
        try lease.lockDisk(location.url)
        let volume = try volumes.volume(at: location.url)
        guard volume.isAppleFormat, !volume.isInternal else { throw MigrationFailure("目录位置或授权已变化，请重新选择目录。") }
        let root = location.url.appendingPathComponent("Maco-Migrations", isDirectory: true)
        guard root.resolvingSymlinksInPath().path == root.path else { return 0 }
        let known = Set(try journal.records().map { $0.id })
        var count = 0
        for url in try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            guard let id = UUID(uuidString: url.lastPathComponent), !known.contains(id) else { continue }
            var status = stat()
            guard lstat(url.path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR,
                  status.st_uid == geteuid(), url.resolvingSymlinksInPath().path == url.path,
                  try manager.contentsOfDirectory(atPath: url.path).isEmpty else { continue }
            try manager.trashItem(at: url, resultingItemURL: nil)
            count += 1
            MigrationLog.shared.write("residue.empty_recycled", fields: ["id": id.uuidString])
        }
        return count
    }

    func cleanFailedArchives(_ value: MigrationRecord) async throws -> Int64 {
        guard !busy else { throw MigrationFailure("已有迁移任务正在运行。") }
        busy = true; defer { busy = false }
        let record = try latest(value)
        let release = try access.access(record.request.targetRoot); defer { release() }
        let lease = try MigrationOperationLease.acquire(); defer { withExtendedLifetime(lease) {} }
        try lease.lockDisk(record.request.targetRoot.url)
        return try await removeFailedArchiveFiles(record)
    }
    private func removeFailedArchiveFiles(_ record: MigrationRecord) async throws -> Int64 {
        guard record.phase == .rolledBack else { throw MigrationFailure("仅可清理已安全回滚任务的压缩文件。") }
        let target = try volumes.volume(at: record.request.targetRoot.url)
        guard target.id == record.targetVolumeID, target.isAppleFormat else { throw MigrationFailure("目录位置或授权已变化，请重新选择目录。") }
        let budget = makeBudget(MigrationCancellation())
        let count = try await MigrationBackgroundWorker.run(.removeArchives, target: record.request.targetRoot, record: record, budget: budget, check: {})
        MigrationLog.shared.write("archive.cleaned", fields: ["id": record.id.uuidString, "files": count, "directory": record.archiveDirectory.path])
        return count
    }


    func prepare(_ request: MigrationRequest, cancellation: MigrationCancellation = MigrationCancellation(), progress: @escaping (MigrationWorkProgress) -> Void = { _ in }) async throws -> MigrationPlan {
        guard !busy else { throw MigrationFailure("已有迁移任务正在运行。") }
        busy = true
        defer { busy = false }
        let lease = try MigrationOperationLease.acquire()
        defer { withExtendedLifetime(lease) {} }
        MigrationLog.shared.write("preflight.validate_source", fields: ["source": request.source.path])
        try await applications.validateSource(request)
        let sourceAccess = try access.access(request.sourceParent)
        defer { sourceAccess() }
        let targetAccess = try access.access(request.targetRoot)
        defer { targetAccess() }
        try validate(request)
        if request.transferMethod == .sevenZip, MigrationArchiveTransfer.tool == nil {
            throw MigrationFailure("7z 压缩组件不可用，请使用完整的 Maco 安装包。")
        }
        let sourceVolume = try volumes.volume(at: request.sourceParent.url)
        let targetVolume = try volumes.volume(at: request.targetRoot.url)
        guard targetVolume.isAppleFormat else { throw MigrationFailure("目标磁盘必须使用 APFS 或 Mac OS 扩展（HFS+）格式；不支持其他或无法识别的格式。") }
        guard sourceVolume.isInternal, sourceVolume.isLocal, !sourceVolume.isReadOnly, !targetVolume.isInternal, targetVolume.isLocal, !targetVolume.isReadOnly,
              targetVolume.supportsLinks, sourceVolume.supportsLinks, sourceVolume.id != targetVolume.id else {
            throw MigrationFailure("请选择内置磁盘上的数据目录及支持符号链接的可写外置本地磁盘。")
        }
        try lease.lockDisk(request.targetRoot.url)
        let budget = makeBudget(cancellation)
        budget.control = cancellation
        if request.transferMethod == .sevenZip {
            progress(.init(stage: "正在检查压缩组件"))
            _ = try await MigrationBackgroundWorker.run(.check, target: request.targetRoot, budget: budget, check: cancellation.check)
        }
        var lastProgress = -Double.infinity
        var scanning = MigrationWorkProgress(stage: "正在扫描数据")
        scanning.stageIndex = 0; scanning.stages = ["统计容量并检查文件读取权限", "检查外置空间及冲突"]
        progress(scanning)
        budget.waiting = { waiting in scanning.waitingForResources = waiting; progress(scanning) }
        var manifest = MigrationManifest.Measurement()
        let measurementRecord = MigrationRecord(id: UUID(), request: request, sourceVolumeID: sourceVolume.id,
                                                 targetVolumeID: targetVolume.id, createdAt: Date(), phase: .preparing)
        _ = try await MigrationBackgroundWorker.run(.measure, target: request.targetRoot, record: measurementRecord, budget: budget, progress: { bytes, files in
            scanning.completedBytes = bytes; scanning.completedFiles = files
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastProgress >= 1 { lastProgress = now; progress(scanning) }
        }, completed: { status in
            manifest.bytes = status.bytes; manifest.fileCount = status.files
            manifest.allocatedBytes = status.result; manifest.ignoredMetadataCount = status.ignoredMetadataCount ?? 0
        }, check: cancellation.check)
        scanning.stageIndex = 1; scanning.stage = "正在检查外置空间及冲突"; scanning.overallFraction = 0.5
        progress(scanning)
        let required = try transferSpace(manifest.bytes, files: manifest.fileCount, request: request)
        guard targetVolume.available >= required else { throw MigrationFailure("外置磁盘空间不足，需要同时保存迁移数据和独立备份。") }
        let conflicts = try journal.records().contains { !$0.phase.isFinished && $0.source == request.source }
        guard !conflicts else { throw MigrationFailure("该目录有未完成的迁移，请先恢复历史任务。") }
        return MigrationPlan(request: request, sourceVolumeID: sourceVolume.id, targetVolumeID: targetVolume.id,
                             fileCount: manifest.fileCount, bytes: manifest.bytes, requiredBytes: required, ignoredMetadataCount: manifest.ignoredMetadataCount, allocatedBytes: manifest.allocatedBytes)
    }

    /// Reuses the common preflight measurement. It never rescans the source or revalidates
    /// the application's signature; execution still rebuilds the content baseline and space budget.
    func updateTransfer(_ plans: [MigrationPlan], method: MigrationTransferMethod, archiveVolume: MigrationArchiveVolume,
                        cancellation: MigrationCancellation = MigrationCancellation(),
                        progress: @escaping (MigrationWorkProgress) -> Void = { _ in }) async throws -> [MigrationPlan] {
        guard !busy, let first = plans.first else { throw MigrationFailure("请先完成第一步的方案检查。") }
        busy = true
        defer { busy = false }
        let lease = try MigrationOperationLease.acquire()
        defer { withExtendedLifetime(lease) {} }
        try cancellation.check()
        let targetAccess = try access.access(first.request.targetRoot)
        defer { targetAccess() }
        progress(.init(stage: "正在更新传输方案"))
        MigrationLog.shared.write("preflight.transfer_started", fields: ["count": plans.count, "method": method.rawValue])
        var updated: [MigrationPlan] = []
        var total: Int64 = 0
        for plan in plans {
            try cancellation.check()
            guard plan.request.targetRoot.path == first.request.targetRoot.path, plan.targetVolumeID == first.targetVolumeID else {
                throw MigrationFailure("来源或目标磁盘已变化，请返回第一步重新检查。")
            }
            let release = try access.access(plan.request.sourceParent)
            defer { release() }
            let request = MigrationRequest(application: plan.request.application, sourceParent: plan.request.sourceParent,
                directoryName: plan.request.directoryName, targetRoot: plan.request.targetRoot, profile: plan.request.profile,
                transferMethod: method, archiveVolume: archiveVolume, performancePolicy: plan.request.performancePolicy)
            try validate(request)
            let source = try volumes.volume(at: request.sourceParent.url)
            let target = try volumes.volume(at: request.targetRoot.url)
            guard source.id == plan.sourceVolumeID, target.id == plan.targetVolumeID,
                  source.isInternal, source.isLocal, !source.isReadOnly, source.supportsLinks,
                  target.isAppleFormat, !target.isInternal, target.isLocal, !target.isReadOnly, target.supportsLinks else {
                throw MigrationFailure("来源或目标磁盘已变化，请返回第一步重新检查。")
            }
            guard try !journal.records().contains(where: { !$0.phase.isFinished && $0.source == request.source }) else {
                throw MigrationFailure("该目录有未完成的迁移，请先恢复历史任务。")
            }
            let required = try transferSpace(plan.bytes, files: plan.fileCount, request: request)
            let sum = total.addingReportingOverflow(required)
            guard !sum.overflow, sum.partialValue <= target.available else {
                throw MigrationFailure("外置磁盘可用空间不足以容纳所选项目的全部数据、备份与预留空间。")
            }
            total = sum.partialValue
            updated.append(.init(request: request, sourceVolumeID: plan.sourceVolumeID, targetVolumeID: plan.targetVolumeID,
                fileCount: plan.fileCount, bytes: plan.bytes, requiredBytes: required,
                ignoredMetadataCount: plan.ignoredMetadataCount, allocatedBytes: plan.allocatedBytes))
        }
        try lease.lockDisk(first.request.targetRoot.url)
        if method == .sevenZip {
            guard MigrationArchiveTransfer.tool != nil else { throw MigrationFailure("7z 压缩组件不可用，请使用完整的 Maco 安装包。") }
            // A volume-size change does not change the component or its execution environment.
            if plans.contains(where: { $0.request.transferMethod != .sevenZip }) {
                progress(.init(stage: "正在检查压缩组件"))
                let budget = makeBudget(cancellation); budget.control = cancellation
                _ = try await MigrationBackgroundWorker.run(.check, target: first.request.targetRoot, budget: budget, check: cancellation.check)
            }
        }
        try cancellation.check()
        let target = try volumes.volume(at: first.request.targetRoot.url)
        guard target.id == first.targetVolumeID, target.isAppleFormat, !target.isInternal, target.isLocal,
              !target.isReadOnly, target.supportsLinks, target.available >= total else {
            throw MigrationFailure("来源或目标磁盘已变化，请返回第一步重新检查。")
        }
        MigrationLog.shared.write("preflight.transfer_completed", fields: ["count": updated.count, "requiredBytes": total, "method": method.rawValue])
        return updated
    }

    /// Explicit destructive alternative for allowlisted regenerable caches only; never used by migration.
    func clearRebuildableCache(_ request: MigrationRequest, cancellation: MigrationCancellation = MigrationCancellation(),
                               progress: @escaping (MigrationWorkProgress) -> Void) async throws {
        guard !busy, let children = request.profile.rebuildableCachePaths else { throw MigrationFailure("此项目不支持删除后重新生成。") }
        busy = true
        defer { busy = false }
        let lease = try MigrationOperationLease.acquire()
        defer { withExtendedLifetime(lease) {} }
        let release = try access.access(request.sourceParent)
        defer { release() }
        try await applications.validateSource(request)
        let root = request.source
        guard sourceAllowed(root), root.resolvingSymlinksInPath().path == root.path,
              request.application.bundleIdentifier == request.profile.bundleIdentifier,
              request.sourceParent.url.resolvingSymlinksInPath().path == request.sourceParent.path,
              !request.directoryName.contains("/"), ![".", "..", ""].contains(request.directoryName),
              try volumes.volume(at: root).isInternal else { throw MigrationFailure("缓存路径已变化，请重新扫描。") }
        guard try !journal.records().contains(where: { $0.source == root && !$0.phase.isFinished }) else {
            throw MigrationFailure("该目录有未完成的迁移，请先恢复历史任务。")
        }
        try await applications.prepareForCacheCleanup(request)
        let budget = makeBudget(cancellation)
        budget.control = cancellation
        var snapshot = MigrationWorkProgress(stage: "正在清理可重建缓存")
        snapshot.stageIndex = 0; snapshot.stages = ["优先使用工具清理命令，不可用时删除", "完成（下次使用自动重新下载或构建）"]
        var bytes: Int64 = 0, files = 0
        var emitted = -Double.infinity
        budget.waiting = { waiting in snapshot.waitingForResources = waiting; progress(snapshot) }
        progress(snapshot)
        MigrationLog.shared.write("cache_cleanup.started", fields: ["source": root.path, "profile": request.profile.rawValue, "paths": children])
        do {
            let cleanRequest = MigrationRequest(application: request.application, sourceParent: request.sourceParent,
                directoryName: request.directoryName, targetRoot: request.sourceParent, profile: request.profile)
            let volume = try volumes.volume(at: root)
            let record = MigrationRecord(id: UUID(), request: cleanRequest, sourceVolumeID: volume.id,
                targetVolumeID: volume.id, createdAt: Date(), phase: .preparing)
            _ = try await MigrationBackgroundWorker.run(.clearCache, target: request.sourceParent, record: record, budget: budget, progress: { removed, count in
                bytes = removed; files = count; snapshot.completedBytes = bytes; snapshot.completedFiles = files
                let now = ProcessInfo.processInfo.systemUptime
                if now - emitted >= 1 {
                    emitted = now; progress(snapshot)
                    MigrationLog.shared.write("cache_cleanup.progress", fields: ["fallbackDeletedBytes": bytes, "fallbackDeletedFiles": files])
                }
            }, event: { value in
                snapshot.stage = value.stage; snapshot.toolCommand = value.name.hasPrefix("command."); progress(snapshot)
                MigrationLog.shared.write("cache_cleanup." + value.name, fields: ["detail": value.detail])
            }, check: cancellation.check)
            snapshot.stage = "缓存清理完成"; snapshot.stageIndex = 1; snapshot.overallFraction = 1
            snapshot.waitingForResources = false; progress(snapshot)
            MigrationLog.shared.write("cache_cleanup.completed", fields: ["source": root.path, "fallbackDeletedBytes": bytes, "fallbackDeletedFiles": files])
        } catch {
            MigrationLog.shared.write("cache_cleanup.failed", fields: ["source": root.path, "message": error.localizedDescription])
            throw MigrationFailure(message: L10n.tr("缓存清理未完成；已经删除的缓存需重新下载或构建，剩余部分可以重试。") + "\n" + error.localizedDescription)
        }
    }

    func resume(_ value: MigrationRecord, cancellation: MigrationCancellation = MigrationCancellation(), progress: @escaping Progress = { _ in }) async throws -> MigrationRecord {
        let record = try latest(value)
        guard record.canResume else { throw MigrationFailure("该任务当前不能继续，请先恢复中断的迁移。") }
        MigrationLog.shared.write("migration.resume_requested", fields: ["id": record.id.uuidString, "phase": record.phase.rawValue])
        if record.phase == .completed, record.originalCleanupStarted == true {
            return try await confirmApplicationValidation(record, cancellation: cancellation, progress: progress)
        }
        if record.request.profile.usesVendorMigration {
            let plan = MigrationPlan(request: record.request, sourceVolumeID: record.sourceVolumeID, targetVolumeID: record.targetVolumeID, fileCount: 0, bytes: 0, requiredBytes: 0)
            return try await backupDocker(plan, cancellation: cancellation, progress: progress, resuming: record)
        }
        if [.restoring, .restoreRecoveryRequired].contains(record.phase) {
            return try await restore(record, cancellation: cancellation, progress: progress, resuming: true)
        }
        let plan = MigrationPlan(request: record.request, sourceVolumeID: record.sourceVolumeID, targetVolumeID: record.targetVolumeID, fileCount: 0, bytes: 0, requiredBytes: 0)
        return try await migrate(plan, cancellation: cancellation, progress: progress, resuming: record)
    }

    private func observePause(_ cancellation: MigrationCancellation, id: UUID) -> UUID {
        cancellation.observePause { [journal] value in
            do { try journal.setPaused(id, value) }
            catch {
                MigrationLog.shared.write("checkpoint.error", fields: ["id": id.uuidString, "message": error.localizedDescription])
                // Fail closed instead of claiming the pause has a durable recovery marker.
                cancellation.cancel()
            }
        }
    }

    func migrate(_ plan: MigrationPlan, cancellation: MigrationCancellation = MigrationCancellation(), progress: @escaping Progress = { _ in }, resuming saved: MigrationRecord? = nil) async throws -> MigrationRecord {
        guard !busy else { throw MigrationFailure("已有迁移任务正在运行。") }
        busy = true
        defer { busy = false }
        let lease = try MigrationOperationLease.acquire()
        defer { withExtendedLifetime(lease) {} }
        let sourceAccess = try access.access(plan.request.sourceParent)
        defer { sourceAccess() }
        let targetAccess = try access.access(plan.request.targetRoot)
        defer { targetAccess() }
        var record = saved ?? MigrationRecord(id: UUID(), request: plan.request, sourceVolumeID: plan.sourceVolumeID,
                                     targetVolumeID: plan.targetVolumeID, createdAt: Date(), phase: .preparing)
        record.sourceBytes = plan.bytes
        let resumeStage = saved?.workProgress?.stageIndex ?? -1
        if saved != nil {
            try assertVolumes(record)
            try await applications.prepareForMigration(record.request)
            try await ensureStopped(record)
            if exists(record.original) { try rollbackOriginal(&record, progress: progress) }
            record.phase = .preparing; record.isResuming = true
        }
        guard !plan.request.profile.usesVendorMigration else { throw MigrationFailure("Docker 磁盘位置需要由 Docker 官方设置迁移。") }
        try await applications.validateSource(plan.request)
        try validate(plan.request)
        try assertVolumes(record)
        try journal.save(record)
        let pauseObserver = observePause(cancellation, id: record.id)
        defer {
            cancellation.removePauseObserver(pauseObserver)
            if record.phase.isFinished { try? journal.setPaused(record.id, false) }
        }
        progress(record)
        try lease.lockDisk(record.request.targetRoot.url)
        let budget = makeBudget(cancellation, policy: record.request.performancePolicy)
        budget.control = cancellation
        let reporter = MigrationProgressReporter(record: record, stages: MigrationStages.migrate(archive: record.request.transferMethod == .sevenZip), progress: progress)
        reporter.checkpoint = { [journal] in try? journal.save($0) }
        budget.waiting = reporter.waiting
        let archive = record.request.transferMethod == .sevenZip
        let offset = archive ? 1 : 0
        let stages = 14 + offset
        var committed = false
        do {
            try cancellation.check(); try budget.check()
            try await applications.prepareForMigration(record.request)
            try await ensureStopped(record)
            reporter.begin(record, "正在校验原始数据", index: 0, count: stages, bytes: plan.bytes, files: plan.fileCount)
            defer { verificationSession?.close(); verificationSession = nil }
            guard saved != nil || !exists(record.transaction) else { throw MigrationFailure("目标迁移目录已存在，已停止以避免覆盖。") }
            try manager.createDirectory(at: record.transaction, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let baseline = try await readBaseline(record.source, record: record, budget: budget, progress: reporter.update, check: cancellation.check)
            record.sourceBytes = baseline.bytes
            let needed = saved == nil ? try transferSpace(baseline.bytes, files: baseline.fileCount, request: record.request)
                : try resumedSpace(record, baseline: baseline, budget: budget)
            guard try volumes.volume(at: record.request.targetRoot.url).available >= needed else {
                throw MigrationFailure("外置磁盘空间不足，需要同时保存迁移数据和独立备份。")
            }
            try transition(&record, to: .backingUp, progress: progress)
            if archive {
                reporter.begin(record, "正在创建 7z 分包", index: 1, count: stages, bytes: nil, files: nil)
                if record.archiveBytes == nil {
                    record.archiveBytes = try await MigrationBackgroundWorker.run(.pack, target: record.request.targetRoot, record: record, budget: budget, progress: reporter.update, activity: reporter.activity, check: cancellation.check)
                    try journal.save(record)
                }
                reporter.begin(record, "正在解包备份数据", index: 2, count: stages, bytes: record.archiveBytes, files: nil)
                if saved == nil || resumeStage <= 2 {
                    _ = try await MigrationBackgroundWorker.run(.backup, target: record.request.targetRoot, record: record, budget: budget, progress: reporter.update, activity: reporter.activity, check: cancellation.check)
                }
            } else {
                reporter.begin(record, "正在备份原始数据", index: 1, count: stages, bytes: baseline.bytes, files: baseline.fileCount)
                _ = try await MigrationBackgroundWorker.run(.copyBackup, target: record.request.targetRoot, record: record, budget: budget, progress: reporter.update, activity: reporter.activity, check: cancellation.check)
            }
            try await equal(record.backup, baseline, cancellation, budget, reporter, record, index: 2 + offset, count: stages)
            try await flush(record.backup, baseline, cancellation, budget, reporter, record, index: 3 + offset, count: stages)
            try await equal(record.source, baseline, cancellation, budget, reporter, record, index: 4 + offset, count: stages)
            try assertVolumes(record)
            try transition(&record, to: .copying, progress: progress)
            reporter.begin(record, "正在创建外置运行副本（优先 APFS 克隆）", index: 5 + offset, count: stages, bytes: baseline.bytes, files: baseline.fileCount)
            if archive {
                if saved == nil || resumeStage <= 5 + offset {
                    _ = try await MigrationBackgroundWorker.run(.data, target: record.request.targetRoot, record: record, budget: budget, progress: reporter.update, activity: reporter.activity, check: cancellation.check)
                }
            } else {
                _ = try await MigrationBackgroundWorker.run(.copyData, target: record.request.targetRoot, record: record, budget: budget, progress: reporter.update, activity: reporter.activity, check: cancellation.check)
            }
            try await equal(record.destination, baseline, cancellation, budget, reporter, record, index: 6 + offset, count: stages)
            try await flush(record.destination, baseline, cancellation, budget, reporter, record, index: 7 + offset, count: stages)
            try await equal(record.source, baseline, cancellation, budget, reporter, record, index: 8 + offset, count: stages)
            try await ensureStopped(record)
            try assertVolumes(record)
            try cancellation.check()
            // Write-ahead state: recovery can always find the original even after a process crash.
            try transition(&record, to: .switching, progress: progress)
            guard !exists(record.original), !isLink(record.source) else { throw MigrationFailure("源路径发生变化，已停止以避免覆盖。") }
            reporter.begin(record, "正在切换数据路径", index: 9 + offset, count: stages, bytes: nil, files: nil)
            try budget.check()
            MigrationLog.shared.write("source.rename", fields: ["id": record.id.uuidString, "from": record.source.path, "to": record.original.path])
            try directories.moveWithinVolume(from: record.source, to: record.original)
            try redirector.install(record)
            MigrationLog.shared.write("link.installed", fields: ["id": record.id.uuidString, "source": record.source.path, "destination": record.destination.path])
            try transition(&record, to: .verifying, progress: progress)
            try assertVolumes(record)
            try ensureOwnedLink(record)
            try await equal(record.original, baseline, cancellation, budget, reporter, record, index: 10 + offset, count: stages)
            try await equal(record.source, baseline, cancellation, budget, reporter, record, index: 11 + offset, count: stages, throughOriginalLink: true)
            try await equal(record.backup, baseline, cancellation, budget, reporter, record, index: 12 + offset, count: stages)
            try await ensureStopped(record)
            try cancellation.check()
            record.phase = .completed
            record.awaitingApplicationValidation = record.request.profile.requiresApplicationValidation
            try journal.save(record)
            committed = true
            progress(record)
            if record.awaitingApplicationValidation == true {
                record.message = L10n.tr(record.request.profile.validationMessageKey)
                try journal.save(record)
                record = reporter.finish(record)
                return record
            }
            // Only release internal storage after both external trees and the link have been verified.
            // The trees may share APFS COW blocks, but subsequent writes remain isolated.
            do {
                try assertVolumes(record)
                record.originalCleanupStarted = true
                try journal.save(record)
                reporter.begin(record, "正在释放内置空间", index: 13 + offset, count: stages, bytes: baseline.bytes, files: baseline.fileCount)
                _ = try await MigrationBackgroundWorker.run(.removeOriginal, target: record.request.targetRoot, record: record, budget: budget, progress: reporter.update, activity: reporter.activity, check: cancellation.check)
                record.originalRemoved = true
            } catch {
                record.message = L10n.tr("迁移已验证，但内置原件未能完全清理；备份和迁移数据均保留。")
            }
            try? journal.save(record)
            record = reporter.finish(record)
            return record
        } catch {
            record = reporter.stopped(record)
            if !committed {
                record.message = error is CancellationError ? L10n.tr("迁移已取消。") : error.localizedDescription
                do {
                    try rollbackOriginal(&record, progress: progress)
                    do { _ = try await removeFailedArchiveFiles(record) }
                    catch { MigrationLog.shared.write("archive.cleanup_failed", fields: ["id": record.id.uuidString, "message": error.localizedDescription]) }
                } catch {
                    record.phase = .recoveryRequired
                    record.message = (record.message ?? "") + "\n" + error.localizedDescription
                    try? journal.save(record)
                    progress(record)
                }
            }
            MigrationLog.shared.write("migration.failed", fields: ["id": record.id.uuidString, "phase": record.phase.rawValue, "message": error.localizedDescription])
            throw error
        }
    }

    func confirmApplicationValidation(_ value: MigrationRecord, cancellation: MigrationCancellation = MigrationCancellation(), progress: @escaping Progress = { _ in }) async throws -> MigrationRecord {
        let record = try latest(value)
        guard !busy, record.phase == .completed, record.awaitingApplicationValidation == true || record.originalCleanupStarted == true, !record.originalRemoved else { throw MigrationFailure("该任务不处于等待应用验证状态。") }
        busy = true
        defer { busy = false }
        let lease = try MigrationOperationLease.acquire()
        defer { withExtendedLifetime(lease) {} }
        let sourceAccess = try access.access(record.request.sourceParent)
        defer { sourceAccess() }
        let targetAccess = try access.access(record.request.targetRoot)
        defer { targetAccess() }
        try lease.lockDisk(record.request.targetRoot.url)
        try assertVolumes(record)
        try ensureOwnedLink(record)
        if record.request.profile.isAppleDevelopment { try await applications.prepareForMigration(record.request) }
        try await ensureStopped(record)
        let budget = makeBudget(cancellation, policy: record.request.performancePolicy)
        budget.control = cancellation
        let pauseObserver = observePause(cancellation, id: record.id)
        defer { cancellation.removePauseObserver(pauseObserver) }
        let reporter = MigrationProgressReporter(record: record, stages: ["校验保留原件", "校验备份", "检查当前运行数据", "清理内置原件"], progress: progress)
        budget.waiting = reporter.waiting
        var updated = record
        if updated.originalCleanupStarted == true { updated.awaitingApplicationValidation = false }
        do {
            reporter.begin(updated, "正在校验保留原件", index: 0, count: 4, bytes: nil, files: nil)
            defer { verificationSession?.close(); verificationSession = nil }
            let baseline = try await readBaseline(record.originalCleanupStarted == true ? record.backup : record.original, record: record, budget: budget, progress: reporter.update, check: cancellation.check)
            reporter.begin(updated, "正在校验备份", index: 1, count: 4, bytes: baseline.bytes, files: baseline.fileCount)
            if record.originalCleanupStarted == true {
                if exists(record.original) { try await verifyBaseline(record.original, remaining: true, progress: reporter.update) }
            } else {
                try await verifyBaseline(record.backup, progress: reporter.update)
            }
            // Running data may have legitimately changed during the user's application validation.
            reporter.begin(updated, "正在检查当前运行数据", index: 2, count: 4, bytes: nil, files: nil)
            _ = try await readBaseline(record.source.resolvingSymlinksInPath(), record: record, budget: budget, progress: reporter.update, check: cancellation.check)
            try cancellation.check()
            updated.originalCleanupStarted = true
            updated.awaitingApplicationValidation = false
            try journal.save(updated)
            reporter.begin(updated, "正在释放内置空间", index: 3, count: 4, bytes: baseline.bytes, files: baseline.fileCount)
            if exists(updated.original) { _ = try await MigrationBackgroundWorker.run(.removeOriginal, target: updated.request.targetRoot, record: updated, budget: budget, progress: reporter.update, activity: reporter.activity, check: cancellation.check) }
            try journal.setPaused(updated.id, false)
            updated.originalRemoved = true; updated.awaitingApplicationValidation = false; updated.message = nil
            try journal.save(updated)
            updated = reporter.finish(updated)
            try journal.save(updated)
            return updated
        } catch {
            updated.message = error is CancellationError ? L10n.tr("内置原件清理已中断，可继续清理。") : error.localizedDescription
            updated = reporter.stopped(updated)
            MigrationLog.shared.write("cleanup.failed", fields: ["id": updated.id.uuidString, "message": updated.message ?? "", "originalCleanupStarted": updated.originalCleanupStarted == true])
            try journal.save(updated)
            progress(updated)
            throw error
        }
    }

    /// Docker's supported disk-image move is performed by Docker itself. This transaction only creates a verified backup.
    func backupDocker(_ plan: MigrationPlan, cancellation: MigrationCancellation = MigrationCancellation(), progress: @escaping Progress = { _ in }, resuming saved: MigrationRecord? = nil) async throws -> MigrationRecord {
        guard !busy, plan.request.profile == .dockerDesktop else { throw MigrationFailure("该任务不是 Docker 备份方案。") }
        busy = true
        defer { busy = false }
        let lease = try MigrationOperationLease.acquire()
        defer { withExtendedLifetime(lease) {} }
        let sourceAccess = try access.access(plan.request.sourceParent)
        defer { sourceAccess() }
        let targetAccess = try access.access(plan.request.targetRoot)
        defer { targetAccess() }
        try await applications.validateSource(plan.request)
        try validate(plan.request)
        var record = saved ?? MigrationRecord(id: UUID(), request: plan.request, sourceVolumeID: plan.sourceVolumeID,
                                     targetVolumeID: plan.targetVolumeID, createdAt: Date(), phase: .preparing)
        record.isResuming = saved != nil
        let pauseObserver = observePause(cancellation, id: record.id)
        defer {
            cancellation.removePauseObserver(pauseObserver)
            if record.phase.isFinished { try? journal.setPaused(record.id, false) }
        }
        try assertVolumes(record)
        try journal.save(record)
        progress(record)
        try lease.lockDisk(record.request.targetRoot.url)
        let budget = makeBudget(cancellation, policy: record.request.performancePolicy)
        budget.control = cancellation
        let reporter = MigrationProgressReporter(record: record, stages: MigrationStages.docker(archive: record.request.transferMethod == .sevenZip), progress: progress)
        reporter.checkpoint = { [journal] in try? journal.save($0) }
        budget.waiting = reporter.waiting
        let offset = record.request.transferMethod == .sevenZip ? 1 : 0
        do {
            try cancellation.check(); try budget.check()
            try await applications.prepareForMigration(record.request)
            try await ensureStopped(record)
            guard MigrationCatalog.hasDockerImage(record.source) else { throw MigrationFailure("未找到 Docker 磁盘映像，请重新扫描。") }
            reporter.begin(record, "正在校验原始数据", index: 0, count: 6, bytes: plan.bytes, files: plan.fileCount)
            defer { verificationSession?.close(); verificationSession = nil }
            guard saved != nil || !exists(record.transaction) else { throw MigrationFailure("目标迁移目录已存在，已停止以避免覆盖。") }
            try manager.createDirectory(at: record.transaction, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let baseline = try await readBaseline(record.source, record: record, budget: budget, progress: reporter.update, check: cancellation.check)
            let needed = saved == nil ? try transferSpace(baseline.bytes, files: baseline.fileCount, request: record.request)
                : try resumedSpace(record, baseline: baseline, budget: budget)
            guard try volumes.volume(at: record.request.targetRoot.url).available >= needed else {
                throw MigrationFailure("外置磁盘空间不足，需要同时保存迁移数据和独立备份。")
            }
            try transition(&record, to: .backingUp, progress: progress)
            if record.request.transferMethod == .sevenZip {
                reporter.begin(record, "正在创建 7z 分包", index: 1, count: 7, bytes: nil, files: nil)
                if record.archiveBytes == nil {
                    record.archiveBytes = try await MigrationBackgroundWorker.run(.pack, target: record.request.targetRoot, record: record, budget: budget, progress: reporter.update, activity: reporter.activity, check: cancellation.check)
                    try journal.save(record)
                }
                reporter.begin(record, "正在解包备份数据", index: 2, count: 7, bytes: record.archiveBytes, files: nil)
                _ = try await MigrationBackgroundWorker.run(.backup, target: record.request.targetRoot, record: record, budget: budget, progress: reporter.update, activity: reporter.activity, check: cancellation.check)
            } else {
                reporter.begin(record, "正在备份原始数据", index: 1, count: 6, bytes: baseline.bytes, files: baseline.fileCount)
                _ = try await MigrationBackgroundWorker.run(.copyBackup, target: record.request.targetRoot, record: record, budget: budget, progress: reporter.update, activity: reporter.activity, check: cancellation.check)
            }
            try await equal(record.backup, baseline, cancellation, budget, reporter, record, index: 2 + offset, count: 6 + offset)
            try await flush(record.backup, baseline, cancellation, budget, reporter, record, index: 3 + offset, count: 6 + offset)
            try await equal(record.source, baseline, cancellation, budget, reporter, record, index: 4 + offset, count: 6 + offset)
            try assertVolumes(record)
            try await ensureStopped(record)
            try cancellation.check()
            reporter.begin(record, "正在准备 Docker 官方迁移路径", index: 5 + offset, count: 6 + offset, bytes: nil, files: nil)
            if !exists(record.destination) { try manager.createDirectory(at: record.destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
            record.phase = .vendorBackupReady
            record.message = L10n.tr("已验证迁移前备份。请在 Docker 设置的 Resources → Advanced → Disk image location 中使用目标路径完成迁移；当前尚未更改 Docker 数据位置。")
            try journal.save(record)
            record = reporter.finish(record)
            return record
        } catch {
            record = reporter.stopped(record)
            record.message = error is CancellationError ? L10n.tr("迁移已取消。") : error.localizedDescription
            // No Docker source or setting has been modified. Preserve backups; remove only derived archives.
            record.phase = .rolledBack
            try? journal.save(record)
            progress(record)
            do { _ = try await removeFailedArchiveFiles(record) }
            catch { MigrationLog.shared.write("archive.cleanup_failed", fields: ["id": record.id.uuidString, "message": error.localizedDescription]) }
            throw error
        }
    }

    /// Crash recovery needs only the original parent; an unplugged target must not prevent local rollback.
    func recover(_ value: MigrationRecord, progress: @escaping Progress = { _ in }) async throws -> MigrationRecord {
        let value = try latest(value)
        guard value.externalSDK == nil else { throw MigrationFailure("请从检查点继续 SDK 恢复；现有副本会保留。") }
        guard !busy, !value.phase.isFinished else { throw MigrationFailure("该任务当前不能恢复。") }
        busy = true
        defer { busy = false }
        let lease = try MigrationOperationLease.acquire()
        defer { withExtendedLifetime(lease) {} }
        let release = try access.access(value.request.sourceParent)
        defer { release() }
        if value.externalSDK != nil { try value.validateExternalSDK(home: home) }
        else { try await applications.validateSource(value.request) }
        try validatePaths(value.request, requireSourceDirectory: false)
        guard try volumes.volume(at: value.request.sourceParent.url).id == value.sourceVolumeID else {
            throw MigrationFailure("源磁盘身份已变化，已停止恢复。")
        }
        var record = value
        try await applications.prepareForMigration(record.request)
        try await ensureStopped(record)
        if record.phase == .restoring || record.phase == .restoreRecoveryRequired {
            // An interrupted restore may have committed the internal directory already. Preserve it.
            if exists(record.source), !isLink(record.source) {
                throw MigrationFailure("恢复过程中已出现本地目录，请核对后再处理；不会覆盖现有数据。")
            }
            if !exists(record.source) {
                try redirector.install(record)
            }
            try ensureOwnedLink(record)
            record.phase = .completed
            record.message = L10n.tr("已恢复外置路径连接，未完成的本地恢复副本保留。")
            try journal.save(record)
            progress(record)
            return record
        }
        try rollbackOriginal(&record, progress: progress)
        return record
    }

    /// Restore the current external data, including changes made after migration, rather than the old backup.
    func registerExternalSDK(_ external: MigrationLocation, parent: MigrationLocation, target: MigrationLocation,
                             configurationHome: MigrationLocation, application: MigrationApplication) throws -> MigrationRecord {
        guard !busy else { throw MigrationFailure("已有迁移任务正在运行。") }
        let lease = try MigrationOperationLease.acquire()
        defer { withExtendedLifetime(lease) {} }
        let releases = try [parent, target, external, configurationHome].map { try access.access($0) }
        defer { releases.forEach { $0() } }
        let request = MigrationRequest(application: application, sourceParent: parent, directoryName: "sdk", targetRoot: target, profile: .androidSDK)
        guard !exists(request.source), isDirectory(external.url), !isLink(external.url) else { throw MigrationFailure("内置 SDK 位置已存在或外置来源无效。") }
        if let existing = try journal.records().first(where: { $0.externalSDK?.path == external.path && $0.source == request.source && $0.phase == .externalRestoreReady }) { return existing }
        let internalVolume = try volumes.volume(at: parent.url), externalVolume = try volumes.volume(at: target.url)
        guard internalVolume.isInternal, !internalVolume.isReadOnly else { throw MigrationFailure("内置磁盘不可写。") }
        var record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: internalVolume.id,
            targetVolumeID: externalVolume.id, createdAt: Date(), phase: .externalRestoreReady)
        record.externalSDK = external; record.sdkConfigurationHome = configurationHome
        try record.validateExternalSDK(home: home)
        try validatePaths(request, requireSourceDirectory: false); try assertVolumes(record)
        try manager.createDirectory(at: record.transaction, withIntermediateDirectories: true)
        record.message = L10n.tr("已有外置 SDK，尚未迁回；外置原数据将保留。")
        try journal.save(record)
        return record
    }

    func stopExternalSDKADB(_ value: MigrationRecord) async throws {
        let record = try latest(value)
        guard !busy, record.phase == .externalRestoreReady, record.externalSDK != nil else { throw MigrationFailure("该任务当前不能恢复。") }
        try record.validateExternalSDK(home: home)
        busy = true
        defer { busy = false }
        let cancellation = MigrationCancellation()
        let budget = makeBudget(cancellation)
        _ = try await MigrationBackgroundWorker.run(.stopSDKADB, target: record.request.targetRoot, record: record,
            budget: budget, check: cancellation.check)
        MigrationLog.shared.write("sdk.adb_stopped", fields: ["source": record.destination.path])
    }

    /// Read-only recovery review; execution repeats safety checks against the latest files.
    func inspectRestore(_ value: MigrationRecord, cancellation: MigrationCancellation = MigrationCancellation(), stopApplications: Bool = true,
                        progress: @escaping Progress = { _ in }) async throws -> MigrationRestorePlan {
        let record = try latest(value)
        guard !busy, [.completed, .externalRestoreReady].contains(record.phase) else { throw MigrationFailure("该任务当前不能恢复。") }
        busy = true
        defer { busy = false }
        let lease = try MigrationOperationLease.acquire()
        defer { withExtendedLifetime(lease) {} }
        let sourceAccess = try access.access(record.request.sourceParent)
        defer { sourceAccess() }
        let targetAccess = try access.access(record.request.targetRoot)
        defer { targetAccess() }
        if record.externalSDK != nil { try record.validateExternalSDK(home: home) }
        else { try await applications.validateSource(record.request) }
        try validatePaths(record.request, requireSourceDirectory: false)
        try assertVolumes(record)
        try ensureOwnedLink(record)
        guard !exists(record.restoreStaging) else { throw MigrationFailure("本地恢复副本已存在，请先核对该目录。") }
        if stopApplications { try await ensureStopped(record) }
        try lease.lockDisk(record.request.targetRoot.url)
        let budget = makeBudget(cancellation, policy: record.request.performancePolicy)
        budget.control = cancellation
        let reporter = MigrationProgressReporter(record: record, stages: ["校验外置当前数据", "核对内置空间"], progress: progress)
        reporter.begin(record, "正在校验当前数据", index: 0, count: 2, bytes: nil, files: nil)
        defer { verificationSession?.close(); verificationSession = nil }
        let baseline = try await readBaseline(record.destination, record: record, budget: budget, progress: reporter.update, check: cancellation.check)
        reporter.begin(record, "核对内置空间", index: 1, count: 2, bytes: nil, files: nil)
        let required = try requiredSpace(baseline.bytes, copies: 1)
        let internalVolume = try volumes.volume(at: record.request.sourceParent.url)
        guard internalVolume.isInternal, internalVolume.isLocal, !internalVolume.isReadOnly,
              internalVolume.available >= required else { throw MigrationFailure("内置磁盘空间不足，无法恢复当前数据。") }
        return MigrationRestorePlan(bytes: baseline.bytes, files: baseline.fileCount, requiredBytes: required, availableBytes: internalVolume.available)
    }

    func restore(_ value: MigrationRecord, cancellation: MigrationCancellation = MigrationCancellation(), progress: @escaping Progress = { _ in }, resuming: Bool = false) async throws -> MigrationRecord {
        let value = try latest(value)
        guard !busy, [.completed, .externalRestoreReady].contains(value.phase) || (resuming && [.restoring, .restoreRecoveryRequired].contains(value.phase)) else { throw MigrationFailure("该任务当前不能恢复。") }
        busy = true
        defer { busy = false }
        let lease = try MigrationOperationLease.acquire()
        defer { withExtendedLifetime(lease) {} }
        let releaseSource = try access.access(value.request.sourceParent)
        defer { releaseSource() }
        let releaseTarget = try access.access(value.request.targetRoot)
        defer { releaseTarget() }
        if value.externalSDK != nil { try value.validateExternalSDK(home: home) }
        else { try await applications.validateSource(value.request) }
        try validatePaths(value.request, requireSourceDirectory: false)
        try assertVolumes(value)
        if resuming, value.externalSDK == nil, !exists(value.source), exists(value.restoreStaging) { try redirector.install(value) }
        if !resuming || isLink(value.source) { try ensureOwnedLink(value) }
        var record = value
        record.isResuming = resuming
        let pauseObserver = observePause(cancellation, id: record.id)
        defer {
            cancellation.removePauseObserver(pauseObserver)
            if record.phase.isFinished { try? journal.setPaused(record.id, false) }
        }
        try lease.lockDisk(record.request.targetRoot.url)
        let budget = makeBudget(cancellation, policy: record.request.performancePolicy)
        budget.control = cancellation
        let stages = MigrationStages.restore + (record.externalSDK == nil ? [] : ["更新 SDK 路径配置"])
        let reporter = MigrationProgressReporter(record: record, stages: stages, progress: progress)
        reporter.checkpoint = { [journal] in try? journal.save($0) }
        budget.waiting = reporter.waiting
        try await applications.prepareForMigration(record.request)
        try await ensureStopped(record)
        reporter.begin(record, "正在校验当前数据", index: 0, count: stages.count, bytes: nil, files: nil)
        defer { verificationSession?.close(); verificationSession = nil }
        let baseline = try await readBaseline(record.destination, record: record, budget: budget, progress: reporter.update, check: cancellation.check)
        if resuming, exists(record.source), !isLink(record.source) {
            try await verifyBaseline(record.source, progress: reporter.update)
            try updateSDKConfiguration(record)
            record.phase = .restored; record.message = L10n.tr("已核对中断恢复的内置数据，外置副本保留。")
            try journal.save(record); record = reporter.finish(record)
            return record
        }
        let needed = try requiredSpace(baseline.bytes, copies: 1) - (resuming ? writtenBytes(record.restoreStaging, baseline: baseline, budget: budget) : 0)
        guard try volumes.volume(at: record.request.sourceParent.url).available >= needed else {
            throw MigrationFailure("内置磁盘空间不足，无法恢复当前数据。")
        }
        guard resuming || !exists(record.restoreStaging) else { throw MigrationFailure("本地恢复副本已存在，请先核对该目录。") }
        try transition(&record, to: .restoring, progress: progress)
        do {
            reporter.begin(record, "正在恢复当前数据", index: 1, count: stages.count, bytes: baseline.bytes, files: baseline.fileCount)
            _ = try await MigrationBackgroundWorker.run(.restore, target: record.request.targetRoot, record: record, budget: budget, progress: reporter.update, activity: reporter.activity, check: cancellation.check)
            try await equal(record.restoreStaging, baseline, cancellation, budget, reporter, record, index: 2, count: stages.count)
            try await flush(record.restoreStaging, baseline, cancellation, budget, reporter, record, index: 3, count: stages.count)
            try await equal(record.destination, baseline, cancellation, budget, reporter, record, index: 4, count: stages.count)
            try assertVolumes(record)
            try await ensureStopped(record)
            try cancellation.check()
            try ensureOwnedLink(record)
            reporter.begin(record, "正在切换为内置目录", index: 5, count: stages.count, bytes: nil, files: nil)
            if exists(record.source) { try redirector.remove(record) }
            do { try directories.moveWithinVolume(from: record.restoreStaging, to: record.source) }
            catch {
                if !exists(record.source), record.externalSDK == nil { try redirector.install(record) }
                throw error
            }
            if record.externalSDK != nil { reporter.begin(record, "更新 SDK 路径配置", index: 6, count: stages.count, bytes: nil, files: nil) }
            try updateSDKConfiguration(record)
            record.phase = .restored
            record.message = L10n.tr(record.externalSDK == nil ? "已恢复当前数据；外置数据及迁移前备份仍保留。" : "SDK 已迁回内置目录并更新终端 SDK 路径；外置原数据保留，请重新打开终端和 IDE。")
            try journal.save(record)
            record = reporter.finish(record)
            return record
        } catch {
            record = reporter.stopped(record)
            if record.externalSDK != nil {
                record.phase = exists(record.restoreStaging) || exists(record.source) ? .restoreRecoveryRequired : .externalRestoreReady
            } else {
                do { try ensureOwnedLink(record); record.phase = .completed }
                catch { record.phase = .restoreRecoveryRequired }
            }
            record.message = error.localizedDescription
            try? journal.save(record)
            progress(record)
            throw error
        }
    }

    private func latest(_ value: MigrationRecord) throws -> MigrationRecord {
        guard let record = try journal.records().first(where: { $0.id == value.id }), record.request == value.request,
              record.sourceVolumeID == value.sourceVolumeID, record.targetVolumeID == value.targetVolumeID else {
            throw MigrationFailure("迁移记录已变化，请刷新后重试。")
        }
        return record
    }

    private func validate(_ request: MigrationRequest) throws {
        try validatePaths(request, requireSourceDirectory: true)
        let base = request.targetRoot.url.appendingPathComponent("Maco-Migrations", isDirectory: true)
        if exists(base), isLink(base) || !isDirectory(base) { throw MigrationFailure("目标迁移目录不可用或是符号链接。") }
    }

    private func validatePaths(_ request: MigrationRequest, requireSourceDirectory: Bool) throws {
        let name = request.directoryName
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0"), !name.hasPrefix(".maco-"),
              !name.lowercased().hasSuffix(".app"), !request.application.bundleIdentifier.isEmpty,
              request.application.bundleIdentifier != Bundle.main.bundleIdentifier else {
            throw MigrationFailure("请选择单个应用的数据子目录，不能迁移应用本身。")
        }
        for location in [request.sourceParent, request.targetRoot] {
            guard location.url.isFileURL, location.url.standardizedFileURL.path == location.path,
                  location.url.resolvingSymlinksInPath().path == location.path, isDirectory(location.url), !isLink(location.url) else {
                throw MigrationFailure("目录位置发生变化或包含路径重定向，请重新选择。")
            }
        }
        let source = request.source.path, target = request.targetRoot.path
        let dockerDefault = MigrationCatalog.home.appendingPathComponent("Library/Containers/com.docker.docker/Data/vms/0/data").path
        let permitted = sourceAllowed(request.source) || (request.profile == .dockerDesktop && request.source.path == dockerDefault)
        guard request.profile == .generic || (request.application.bundleIdentifier == request.profile.bundleIdentifier),
              permitted, target != source, !target.hasPrefix(source + "/"), !source.hasPrefix(target + "/") else {
            throw MigrationFailure("不能迁移系统目录、用户主目录、容器目录或互相包含的路径。")
        }
        if requireSourceDirectory, !isDirectory(request.source) || isLink(request.source) {
            throw MigrationFailure("源数据必须是尚未迁移的真实目录。")
        }
    }

    nonisolated static func defaultSourceAllowed(_ url: URL) -> Bool {
        MigrationCatalog.defaultSourceAllowed(url)
    }

    private func rollbackOriginal(_ record: inout MigrationRecord, progress: Progress) throws {
        record.phase = .rollingBack
        try journal.save(record)
        progress(record)
        if exists(record.original) {
            guard isDirectory(record.original), !isLink(record.original) else { throw MigrationFailure("原始数据保留目录异常，请手动核对。") }
            if exists(record.source) {
                try ensureOwnedLink(record)
                try redirector.remove(record)
            }
            try directories.moveWithinVolume(from: record.original, to: record.source)
        } else {
            guard exists(record.source), !isLink(record.source), isDirectory(record.source) else {
                throw MigrationFailure("原始目录无法确认，请保留所有副本并手动恢复。")
            }
        }
        record.phase = .rolledBack
        try journal.save(record)
        progress(record)
    }

    private func assertVolumes(_ record: MigrationRecord) throws {
        let target = try volumes.volume(at: record.request.targetRoot.url)
        guard target.isAppleFormat else {
            throw MigrationFailure("目标磁盘必须使用 APFS 或 Mac OS 扩展（HFS+）格式；不支持其他或无法识别的格式。")
        }
        guard target.isLocal, !target.isReadOnly, !target.isInternal, target.supportsLinks else {
            throw MigrationFailure("请选择内置磁盘上的数据目录及支持符号链接的可写外置本地磁盘。")
        }
        guard try volumes.volume(at: record.request.sourceParent.url).id == record.sourceVolumeID,
              target.id == record.targetVolumeID else {
            throw MigrationFailure("磁盘已断开或身份发生变化，迁移已停止。")
        }
    }
    private func ensureStopped(_ record: MigrationRecord) async throws {
        try await applications.ensureQuiescent(record.request, retainingOriginal: record.original)
    }
    private func ensureOwnedLink(_ record: MigrationRecord) throws {
        if record.externalSDK != nil {
            try record.validateExternalSDK(home: home)
            guard !exists(record.source) else { throw MigrationFailure("内置 SDK 位置已存在或外置来源无效。") }
        } else { try redirector.verify(record) }
    }
    private func updateSDKConfiguration(_ record: MigrationRecord) throws {
        guard let external = record.externalSDK, let configurationHome = record.sdkConfigurationHome else { return }
        let release = try access.access(configurationHome)
        defer { release() }
        try AndroidSDKRestoreConfiguration.update(home: configurationHome.url, source: external.url,
            destination: record.source, backup: record.transaction.appendingPathComponent("configuration-backup"))
    }
    private func transition(_ record: inout MigrationRecord, to phase: MigrationRecord.Phase, progress: Progress) throws {
        record.phase = phase
        try journal.save(record)
        progress(record)
        try checkpoint(phase)
    }
    private func readBaseline(_ url: URL, record: MigrationRecord, budget: MigrationWorkBudget,
                              progress: @escaping (Int64, Int) -> Void, check: @escaping () throws -> Void) async throws -> MigrationManifest {
        verificationSession?.close(); verificationSession = nil
        let (manifest, session) = try await MigrationVerificationSession.open(url, record: record, budget: budget, progress: progress, check: check)
        verificationSession = session
        return manifest
    }
    private func verifyBaseline(_ url: URL, follow: Bool = false, remaining: Bool = false,
                                progress: @escaping (Int64, Int) -> Void) async throws {
        guard let verificationSession else { throw MigrationFailure("后台任务参数无效。") }
        try await verificationSession.verify(url, follow: follow, remaining: remaining, progress: progress)
    }
    private func equal(_ url: URL, _ expected: MigrationManifest, _ cancellation: MigrationCancellation,
                       _ budget: MigrationWorkBudget, _ reporter: MigrationProgressReporter, _ record: MigrationRecord,
                       index: Int, count: Int, throughOriginalLink: Bool = false) async throws {
        reporter.begin(record, "正在逐文件校验", index: index, count: count, bytes: expected.bytes, files: expected.fileCount)
        try await verifyBaseline(url, follow: throughOriginalLink, progress: reporter.update)
    }
    private func flush(_ url: URL, _ manifest: MigrationManifest, _ cancellation: MigrationCancellation,
                       _ budget: MigrationWorkBudget, _ reporter: MigrationProgressReporter, _ record: MigrationRecord,
                       index: Int, count: Int) async throws {
        reporter.begin(record, "正在同步写入磁盘", index: index, count: count, bytes: nil, files: manifest.fileCount)
        let operation: MigrationBackgroundJob.Operation
        if url == record.backup { operation = .syncBackup }
        else if url == record.destination { operation = .syncData }
        else if url == record.restoreStaging { operation = .syncRestore }
        else { throw MigrationFailure("后台任务参数无效。") }
        _ = try await MigrationBackgroundWorker.run(operation, target: record.request.targetRoot, record: record,
            budget: budget, progress: reporter.update, check: cancellation.check)
    }

    private func writtenBytes(_ root: URL, baseline: MigrationManifest, budget: MigrationWorkBudget) throws -> Int64 {
        guard exists(root), !isLink(root), root.resolvingSymlinksInPath().path == root.path else { return 0 }
        var bytes: Int64 = 0
        try baseline.forEach(kind: "file") { relative, entry in
            try budget.check(entry: true)
            let url = root.appendingPathComponent(relative)
            var value = stat()
            if lstat(url.path, &value) == 0, value.st_mode & S_IFMT == S_IFREG, value.st_uid == geteuid(),
               value.st_nlink == 1, value.st_size <= entry.bytes { bytes += Int64(value.st_size) }
        }
        return bytes
    }
    private func resumedSpace(_ record: MigrationRecord, baseline: MigrationManifest, budget: MigrationWorkBudget) throws -> Int64 {
        let archive = record.request.transferMethod == .sevenZip
        var needed = try requiredSpace(baseline.bytes, copies: archive && record.archiveBytes == nil ? 3 : 2)
        if !archive {
            needed -= try writtenBytes(record.backup, baseline: baseline, budget: budget)
            if !record.request.profile.usesVendorMigration { needed -= try writtenBytes(record.destination, baseline: baseline, budget: budget) }
        }
        return max(64 * 1024 * 1024, needed)
    }

    private func transferSpace(_ bytes: Int64, files: Int, request: MigrationRequest) throws -> Int64 {
        let archive = request.transferMethod == .sevenZip
        let copies = try requiredSpace(bytes, copies: archive ? 3 : 2)
        let (metadata, overflow) = Int64(files).multipliedReportingOverflow(by: archive ? 16 * 1024 : 0)
        let (total, extraOverflow) = copies.addingReportingOverflow(metadata)
        guard !overflow, !extraOverflow else { throw MigrationFailure("数据大小超出可处理范围。") }
        return total
    }
    private func requiredSpace(_ bytes: Int64, copies: Int64) throws -> Int64 {
        let (size, overflow) = bytes.multipliedReportingOverflow(by: copies)
        let (total, extraOverflow) = size.addingReportingOverflow(64 * 1024 * 1024)
        guard !overflow, !extraOverflow else { throw MigrationFailure("数据大小超出可处理范围。") }
        return total
    }
    private func exists(_ url: URL) -> Bool { (try? manager.attributesOfItem(atPath: url.path)) != nil }
    private func isDirectory(_ url: URL) -> Bool { (try? manager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory }
    private func isLink(_ url: URL) -> Bool { (try? manager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink }
}
