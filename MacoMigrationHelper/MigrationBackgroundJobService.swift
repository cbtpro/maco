import Foundation
import Darwin

/// Runs fixed transfers and allowlisted vendor cache cleanup for the authenticated Maco client; no arbitrary command API.
final class MigrationBackgroundJobService {
    private let clientPID: Int32
    init(clientPID: Int32) { self.clientPID = clientPID; status.workerPID = getpid() }
    private let lock = NSLock()
    private var status = MigrationBackgroundJobStatus()
    private var started = false
    private let cancellation = MigrationCancellation()
    func cancel() { cancellation.cancel() }
    func setPaused(_ value: Bool) { cancellation.setPaused(value) }
    func snapshot() -> Data? {
        lock.lock(); defer { lock.unlock() }
        return try? JSONEncoder().encode(status)
    }
    func start(_ data: Data) throws {
        lock.lock(); defer { lock.unlock() }
        guard !started, data.count < 1024 * 1024 else { throw MigrationFailure("后台任务参数无效。") }
        let job = try JSONDecoder().decode(MigrationBackgroundJob.self, from: data)
        let directoryLease = try SandboxDirectoryGrants.acquire()
        try validate(job)
        started = true
        DispatchQueue.global(qos: .utility).async { [self] in
            defer { withExtendedLifetime(directoryLease) {} }
            do {
                let lease = job.operation == .measureCandidate ? nil : try MigrationOperationLease.acquire()
                defer { withExtendedLifetime(lease) {} }
                let budget = MigrationWorkBudget(limits: job.record?.request.performancePolicy?.limits ?? .balanced, sample: { try MigrationWorkBudget.systemSample(including: self.clientPID) }, cancel: cancellation.check)
                budget.control = cancellation
                budget.waiting = { [self] value in
                    lock.lock(); status.waitingForResources = value; lock.unlock()
                }
                let result: Int64
                switch job.operation {
                case .benchmark:
                    let record = job.record!
                    let report = try SystemPerformanceProbe.run(sourceDirectory: record.request.sourceParent.url, targetDirectory: job.target.url,
                        sourceID: record.sourceVolumeID, targetID: record.targetVolumeID, check: cancellation.check) { stage in
                        self.lock.lock(); self.status.performanceStage = stage; self.lock.unlock()
                    }
                    lock.lock(); status.performanceReport = report; lock.unlock()
                    result = 0
                case .removeArchives:
                    result = try MigrationArchiveTransfer.cleanupFailed(job.record!, check: cancellation.check)
                case .check:
                    try MigrationArchiveTransfer.checkComponent(target: job.target, budget: budget, check: cancellation.check)
                    result = 0
                case .stopSDKADB:
                    guard DistributionCapabilities.controlsOtherApplications else { throw MigrationFailure(L10n.tr(DistributionCapabilities.manualProcessPreparation)) }
                    let tool = job.record!.externalSDK!.url.appendingPathComponent("platform-tools/adb")
                    guard tool.resolvingSymlinksInPath().path == tool.path, FileManager.default.isExecutableFile(atPath: tool.path) else { throw MigrationFailure("SDK 的 adb 程序不可用。") }
                    let process = Process()
                    process.executableURL = tool; process.arguments = ["kill-server"]
                    process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
                    try process.run()
                    let deadline = ProcessInfo.processInfo.systemUptime + 15
                    while process.isRunning {
                        if ProcessInfo.processInfo.systemUptime > deadline { process.terminate(); throw MigrationFailure("停止 ADB 服务超时，请手动处理。") }
                        do { try cancellation.check() } catch { process.terminate(); throw error }
                        Thread.sleep(forTimeInterval: 0.1)
                    }
                    guard process.terminationStatus == 0 else { throw MigrationFailure("停止 ADB 服务失败，请手动处理。") }
                    result = 0
                case .clearCache:
                    let request = job.record!.request
                    let tools = MigrationCacheTools.discover(profile: request.profile, source: request.source)
                    try MigrationCacheCleaner.clean(request, tools: tools, budget: budget,
                        execute: { try MigrationArchiveTransfer.runCacheCommand($0, budget: budget, check: self.cancellation.check) },
                        progress: update, event: { [self] event in
                            lock.lock(); if status.cacheEvents == nil { status.cacheEvents = [] }
                            if status.cacheEvents!.count < 32 { status.cacheEvents!.append(event) }; lock.unlock()
                        }, check: cancellation.check)
                    result = 0
                case .measureCandidate:
                    let root = try Self.capacityRoot(job.candidate!)
                    let measured = try MigrationManifest.measure(root, budget: budget, progress: update, check: cancellation.check)
                    update(measured.bytes, measured.fileCount)
                    result = measured.allocatedBytes
                case .measure:
                    let measured = try MigrationManifest.measure(job.record!.source, requireReadableFiles: true, budget: budget, progress: update, check: cancellation.check)
                    update(measured.bytes, measured.fileCount)
                    lock.lock(); status.ignoredMetadataCount = measured.ignoredMetadataCount; lock.unlock()
                    result = measured.allocatedBytes
                case .pack:
                    let record = job.record!
                    let manifest = try MigrationManifest.inventory(record.source, record: record, budget: budget, check: cancellation.check)
                    result = try MigrationArchiveTransfer.pack(record.source, record: record, manifest: manifest, budget: budget, activity: updateActivity, progress: update, check: cancellation.check)
                case .backup:
                    let record = job.record!
                    let destination = record.backup
                    try MigrationArchiveTransfer.extract(record, to: destination, budget: budget, activity: updateActivity, progress: update, check: cancellation.check)
                    try MigrationArchiveTransfer.preserveSourceQuarantine(record.source, destination: destination, manifest: try MigrationManifest.inventory(record.source, record: record, budget: budget, check: cancellation.check), budget: budget, check: cancellation.check)
                    result = 0
                case .syncBackup, .syncData, .syncRestore:
                    try MigrationDurability.backgroundTree(job.operation, record: job.record!, budget: budget, progress: update, check: cancellation.check)
                    result = 0
                case .removeOriginal:
                    try MigrationFileCopier.removeOriginal(job.record!.original, budget: budget, progress: update)
                    result = 0
                case .copyBackup, .copyData, .data, .restore:
                    let record = job.record!
                    let source = job.operation == .copyBackup ? record.source : ([.copyData, .data].contains(job.operation) ? record.backup : record.destination)
                    let destination = job.operation == .copyBackup ? record.backup : ([.copyData, .data].contains(job.operation) ? record.destination : record.restoreStaging)
                    let manifest = try MigrationManifest.inventory(source, record: record, budget: budget, check: cancellation.check)
                    try MigrationFileCopier.copy(source, to: destination, manifest: manifest, budget: budget, resume: record.isResuming == true, preferClones: [.copyData, .data].contains(job.operation), activity: updateActivity, progress: update, check: cancellation.check)
                    result = 0
                }
                lock.lock(); status.result = result; status.done = true; lock.unlock()
            } catch {
                lock.lock(); status.error = error.localizedDescription; status.done = true; lock.unlock()
            }
        }
    }
    private func updateActivity(_ value: MigrationTransferActivity) {
        lock.lock(); status.transferActivity = value; lock.unlock()
    }
    private func update(_ bytes: Int64, _ files: Int) {
        lock.lock(); status.bytes = bytes; status.files = files; lock.unlock()
    }
    /// Read-only access is restricted to catalog paths, including the resolved Docker image.
    private static func capacityRoot(_ candidate: MigrationCandidate) throws -> URL {
        let source = URL(fileURLWithPath: candidate.sourcePath)
        let permitted: Bool
        if candidate.profile == .generic, let parent = candidate.authorizedParent, let bookmark = parent.bookmark {
            var stale = false
            let authorized = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
            permitted = !stale && authorized.standardizedFileURL.path == parent.path &&
                authorized.resolvingSymlinksInPath().path == parent.path && source.deletingLastPathComponent().path == parent.path &&
                MigrationCatalog.defaultSourceAllowed(source) && !source.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") })
        } else {
            permitted = MigrationCatalog.permits(candidate.profile, bundleIdentifier: candidate.application.bundleIdentifier, source: source)
        }
        guard candidate.state != .unavailable, source.standardizedFileURL.path == source.path,
              permitted else {
            throw MigrationFailure("缓存路径已变化，请重新扫描。")
        }
        let root: URL
        if candidate.profile == .dockerDesktop {
            guard let image = ["Docker.raw", "Docker.qcow2"].map({ source.appendingPathComponent($0) })
                .first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { throw POSIXError(.ENOENT) }
            root = image.resolvingSymlinksInPath()
        } else { root = source.resolvingSymlinksInPath() }
        guard root.path == candidate.resolvedDataPath else { throw MigrationFailure("缓存路径已变化，请重新扫描。") }
        return root
    }
    private func validate(_ job: MigrationBackgroundJob) throws {
        if job.operation == .measureCandidate {
            guard let candidate = job.candidate else { throw MigrationFailure("统计参数无效。") }
            _ = try Self.capacityRoot(candidate)
            return
        }
        func authorized(_ location: MigrationLocation) throws {
            guard let bookmark = location.bookmark else { throw MigrationFailure("目录授权缺失，请重新选择目录。") }
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
            guard !stale, url.standardizedFileURL.path == location.path,
                  url.resolvingSymlinksInPath().path == location.path else { throw MigrationFailure("目录位置或授权已变化，请重新选择目录。") }
        }
        try authorized(job.target)
        let volume = try LocalMigrationVolumes().volume(at: job.target.url)
        if job.operation == .clearCache {
            guard let record = job.record, record.request.sourceParent == job.target,
                  record.request.targetRoot == job.target, record.sourceVolumeID == volume.id,
                  volume.isInternal, volume.isLocal, !volume.isReadOnly,
                  record.request.profile.rebuildableCachePaths != nil,
                  record.source.standardizedFileURL.path == record.source.path,
                  record.source.deletingLastPathComponent().path == job.target.path,
                  record.source.resolvingSymlinksInPath().path == record.source.path,
                  MigrationCatalog.permits(record.request.profile, bundleIdentifier: record.request.application.bundleIdentifier, source: record.source) else {
                throw MigrationFailure("缓存路径已变化，请重新扫描。")
            }
            return
        }
        guard volume.isAppleFormat, !volume.isInternal, volume.isLocal, !volume.isReadOnly else { throw MigrationFailure("目标磁盘必须使用 APFS 或 Mac OS 扩展（HFS+）格式；不支持其他或无法识别的格式。") }
        guard job.operation != .check else { return }
        guard let record = job.record, record.request.targetRoot == job.target,
              record.targetVolumeID == volume.id,
              record.source.standardizedFileURL.path == record.source.path,
              record.request.directoryName == record.source.lastPathComponent,
              record.source.path.hasPrefix(MigrationCatalog.home.path + "/"),
              record.transaction.resolvingSymlinksInPath().path == record.transaction.path else { throw MigrationFailure("后台任务参数无效。") }
        if job.operation == .removeArchives {
            guard record.phase == .rolledBack, !record.originalRemoved, record.externalSDK == nil else { throw MigrationFailure("后台任务参数无效。") }
            return // Only generated archive names in this owned transaction may be removed.
        }
        if let external = record.externalSDK {
            try record.validateExternalSDK()
            try authorized(external)
            guard [.restore, .syncRestore, .stopSDKADB].contains(job.operation) else { throw MigrationFailure("后台任务参数无效。") }
        }
        if job.operation == .stopSDKADB {
            guard record.externalSDK != nil, record.phase == .externalRestoreReady else { throw MigrationFailure("后台任务参数无效。") }
        }
        if record.externalSDK != nil {
            var sourceItem = stat()
            guard lstat(record.source.path, &sourceItem) != 0, errno == ENOENT else { throw MigrationFailure("后台任务参数无效。") }
        } else if [.restore, .syncRestore, .removeOriginal].contains(job.operation) {
            let target = try FileManager.default.destinationOfSymbolicLink(atPath: record.source.path)
            guard URL(fileURLWithPath: target).standardizedFileURL.path == record.destination.path,
                  record.destination.resolvingSymlinksInPath().path == record.destination.path else { throw MigrationFailure("后台任务参数无效。") }
        } else {
            guard record.source.resolvingSymlinksInPath().path == record.source.path else { throw MigrationFailure("后台任务参数无效。") }
        }
        if job.operation == .removeOriginal {
            let sourceVolume = try LocalMigrationVolumes().volume(at: record.request.sourceParent.url)
            guard sourceVolume.id == record.sourceVolumeID, sourceVolume.isInternal,
                  sourceVolume.isLocal, !sourceVolume.isReadOnly, record.phase == .completed, record.originalCleanupStarted == true,
                  record.original.resolvingSymlinksInPath().path == record.original.path else { throw MigrationFailure("后台任务参数无效。") }
        }
        if [.pack, .backup, .data].contains(job.operation), record.request.transferMethod != .sevenZip { throw MigrationFailure("后台任务参数无效。") }
        try authorized(record.request.sourceParent)
        let permitted = record.request.profile == .generic
            ? MigrationCatalog.defaultSourceAllowed(record.source) && !record.source.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") })
            : MigrationCatalog.permits(record.request.profile, bundleIdentifier: record.request.application.bundleIdentifier, source: record.source)
        guard permitted else { throw MigrationFailure("后台任务参数无效。") }
        if let policy = record.request.performancePolicy {
            guard policy.sourceVolumeID == record.sourceVolumeID, policy.targetVolumeID == record.targetVolumeID else { throw MigrationFailure("后台任务参数无效。") }
        }
        if job.operation == .benchmark {
            let sourceVolume = try LocalMigrationVolumes().volume(at: record.request.sourceParent.url)
            guard sourceVolume.id == record.sourceVolumeID, sourceVolume.isInternal, sourceVolume.isLocal, !sourceVolume.isReadOnly else {
                throw MigrationFailure("来源或目标磁盘已变化，请返回第一步重新检查。")
            }
            return
        }
        if job.operation == .measure { return }
        var item = stat()
        guard lstat(record.transaction.path, &item) == 0, item.st_uid == getuid(), item.st_mode & S_IFMT == S_IFDIR else { throw MigrationFailure("后台任务参数无效。") }
    }
}
