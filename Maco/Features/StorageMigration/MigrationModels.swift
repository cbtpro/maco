import Foundation

final class MigrationCancellation {
    private let condition = NSCondition()
    private let now: () -> TimeInterval
    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.now = now }
    private var cancelled = false
    private var paused = false
    private var pauseStarted: TimeInterval?
    private var pausedSeconds: TimeInterval = 0
    private var observers: [UUID: (Bool) -> Void] = [:]
    var isPaused: Bool { condition.lock(); defer { condition.unlock() }; return paused }
    var totalPaused: TimeInterval {
        condition.lock(); defer { condition.unlock() }
        return pausedSeconds + (pauseStarted.map { now() - $0 } ?? 0)
    }
    func setPaused(_ value: Bool) {
        condition.lock()
        guard !cancelled, paused != value else { condition.unlock(); return }
        paused = value
        if value { pauseStarted = now() }
        else { pausedSeconds += now() - (pauseStarted ?? now()); pauseStarted = nil }
        let callbacks = Array(observers.values)
        condition.broadcast(); condition.unlock()
        callbacks.forEach { $0(value) }
    }
    @discardableResult
    func observePause(_ callback: @escaping (Bool) -> Void) -> UUID {
        condition.lock(); let id = UUID(); observers[id] = callback; let value = paused; condition.unlock()
        callback(value); return id
    }
    func removePauseObserver(_ id: UUID) { condition.lock(); observers.removeValue(forKey: id); condition.unlock() }
    func cancel() {
        condition.lock(); cancelled = true; condition.broadcast(); condition.unlock()
    }
    func check() throws {
        condition.lock()
        while paused && !cancelled && !Task.isCancelled { _ = condition.wait(until: Date().addingTimeInterval(0.2)) }
        let value = cancelled; condition.unlock()
        if value || Task.isCancelled { throw CancellationError() }
    }
}

// Compatibility names keep journal/bookmark schemas and existing adapters stable.
typealias MigrationLocation = DirectoryLocation

struct MigrationApplication: Codable, Equatable {
    let name: String
    let bundleIdentifier: String
    let path: String
}

struct MigrationRequest: Codable, Equatable {
    let application: MigrationApplication
    let sourceParent: MigrationLocation
    let directoryName: String
    let targetRoot: MigrationLocation
    let profile: MigrationProfile
    let transferMethod: MigrationTransferMethod
    let archiveVolume: MigrationArchiveVolume
    let performancePolicy: MigrationExecutionPolicy?

    init(application: MigrationApplication, sourceParent: MigrationLocation, directoryName: String,
         targetRoot: MigrationLocation, profile: MigrationProfile = .generic, transferMethod: MigrationTransferMethod = .direct, archiveVolume: MigrationArchiveVolume = .mib512, performancePolicy: MigrationExecutionPolicy? = nil) {
        self.application = application; self.sourceParent = sourceParent; self.directoryName = directoryName
        self.targetRoot = targetRoot; self.profile = profile
        self.transferMethod = transferMethod; self.archiveVolume = archiveVolume; self.performancePolicy = performancePolicy
    }
    private enum CodingKeys: String, CodingKey { case application, sourceParent, directoryName, targetRoot, profile, transferMethod, archiveVolume, performancePolicy }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        application = try values.decode(MigrationApplication.self, forKey: .application)
        sourceParent = try values.decode(MigrationLocation.self, forKey: .sourceParent)
        directoryName = try values.decode(String.self, forKey: .directoryName)
        targetRoot = try values.decode(MigrationLocation.self, forKey: .targetRoot)
        profile = try values.decodeIfPresent(MigrationProfile.self, forKey: .profile) ?? .generic
        transferMethod = try values.decodeIfPresent(MigrationTransferMethod.self, forKey: .transferMethod) ?? .direct
        archiveVolume = try values.decodeIfPresent(MigrationArchiveVolume.self, forKey: .archiveVolume) ?? .mib512
        performancePolicy = try values.decodeIfPresent(MigrationExecutionPolicy.self, forKey: .performancePolicy)
    }
    var source: URL { sourceParent.url.appendingPathComponent(directoryName, isDirectory: true) }
}

struct MigrationPlan {
    let request: MigrationRequest
    let sourceVolumeID: String
    let targetVolumeID: String
    let fileCount: Int
    let bytes: Int64
    let requiredBytes: Int64
    var ignoredMetadataCount = 0
    var allocatedBytes: Int64 = 0
}

struct MigrationRecord: Codable, Identifiable {
    enum Phase: String, Codable {
        case preparing, backingUp, copying, switching, verifying, completed, rollingBack, rolledBack, recoveryRequired, restoring, restoreRecoveryRequired, restored, vendorBackupReady, externalRestoreReady
        var title: String {
            switch self {
            case .externalRestoreReady: return L10n.tr("外置数据待迁回")
            case .preparing: return L10n.tr("正在检查迁移条件")
            case .backingUp: return L10n.tr("正在备份原始数据")
            case .copying: return L10n.tr("正在复制并校验数据")
            case .switching: return L10n.tr("正在切换数据路径")
            case .verifying: return L10n.tr("正在验证迁移结果")
            case .completed: return L10n.tr("迁移完成")
            case .rollingBack: return L10n.tr("正在回滚迁移")
            case .rolledBack: return L10n.tr("已回滚，原始数据保留")
            case .recoveryRequired: return L10n.tr("需要恢复迁移")
            case .restoring: return L10n.tr("正在恢复到原磁盘")
            case .restoreRecoveryRequired: return L10n.tr("需要恢复中断的还原")
            case .restored: return L10n.tr("已恢复到原磁盘")
            case .vendorBackupReady: return L10n.tr("Docker 备份完成，等待官方迁移")
            }
        }
        var isFinished: Bool { [.completed, .rolledBack, .restored, .vendorBackupReady, .externalRestoreReady].contains(self) }
    }
    let id: UUID
    let request: MigrationRequest
    let sourceVolumeID: String
    let targetVolumeID: String
    let createdAt: Date
    var phase: Phase
    var message: String?
    var originalRemoved = false
    var isPaused: Bool?
    var isResuming: Bool?
    var originalCleanupStarted: Bool?
    var awaitingApplicationValidation: Bool?
    var workProgress: MigrationWorkProgress?
    var sourceBytes: Int64?
    var canResume: Bool { (phase == .completed && !originalRemoved && originalCleanupStarted == true) || [.preparing, .backingUp, .copying, .switching, .verifying, .restoring, .restoreRecoveryRequired].contains(phase) }
    var source: URL { request.source }
    var original: URL { request.sourceParent.url.appendingPathComponent(".maco-original-\(id.uuidString)", isDirectory: true) }
    var transaction: URL { request.targetRoot.url.appendingPathComponent("Maco-Migrations", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true) }
    var archiveLayoutVersion: Int? = 2
    var archiveDirectory: URL { archiveLayoutVersion == 2 ? transaction.appendingPathComponent("archives", isDirectory: true) : transaction }
    var archiveBase: URL { archiveDirectory.appendingPathComponent("transfer.7z") }
    var externalSDK: MigrationLocation? = nil
    var sdkConfigurationHome: MigrationLocation? = nil
    var archiveBytes: Int64?
    var backup: URL { transaction.appendingPathComponent("backup", isDirectory: true) }
    var destination: URL { externalSDK?.url ?? transaction.appendingPathComponent("data", isDirectory: true) }
    var restoreStaging: URL { request.sourceParent.url.appendingPathComponent(".maco-restore-\(id.uuidString)", isDirectory: true) }
}

struct MigrationFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ key: String) { message = L10n.tr(key) }
    init(message: String) { self.message = message }
}

typealias MigrationVolume = DiskVolume
typealias MigrationVolumeProviding = VolumeInspecting
typealias MigrationAccessProviding = DirectoryAccessProviding

/// Feature adapters translate infrastructure errors into existing user-facing migration messages.
struct LocalMigrationVolumes: VolumeInspecting {
    func volume(at url: URL) throws -> DiskVolume {
        do { return try LocalVolumeInspector().volume(at: url) }
        catch VolumeInspectionError.incompleteProperties { throw MigrationFailure("无法确定磁盘属性，请选择本地磁盘目录。") }
    }
}

struct SecurityScopedMigrationAccess: DirectoryAccessProviding {
    static func location(_ url: URL) throws -> DirectoryLocation { try SecurityScopedDirectoryAccess.location(url) }
    func access(_ location: DirectoryLocation) throws -> () -> Void {
        do { return try SecurityScopedDirectoryAccess().access(location) }
        catch DirectoryAccessError.unavailableInTestHost { throw MigrationFailure("预览或测试不能访问真实迁移目录。") }
        catch DirectoryAccessError.missingBookmark { throw MigrationFailure("目录授权缺失，请重新选择目录。") }
        catch DirectoryAccessError.changedBookmark { throw MigrationFailure("目录位置或授权已变化，请重新选择目录。") }
    }
}

@MainActor
protocol MigrationApplicationControlling {
    func quit(_ application: MigrationApplication) async throws
    func isRunning(_ application: MigrationApplication) -> Bool
    func validateSource(_ request: MigrationRequest) async throws
    func prepareForMigration(_ request: MigrationRequest) async throws
    func prepareForCacheCleanup(_ request: MigrationRequest) async throws
    func ensureQuiescent(_ request: MigrationRequest) async throws
    func ensureQuiescent(_ request: MigrationRequest, retainingOriginal original: URL) async throws
}

extension MigrationApplicationControlling {
    func validateSource(_ request: MigrationRequest) async throws {
        guard request.profile == .generic else { throw MigrationFailure("专属迁移目录与自动识别结果不一致，请重新扫描。") }
    }
    func prepareForMigration(_ request: MigrationRequest) async throws { try await quit(request.application) }
    func prepareForCacheCleanup(_ request: MigrationRequest) async throws {
        try await prepareForMigration(request)
        try await ensureQuiescent(request)
    }
    func ensureQuiescent(_ request: MigrationRequest) async throws {
        guard !isRunning(request.application) else { throw MigrationFailure("应用仍在运行或已重新启动，请退出后重试。") }
    }
    func ensureQuiescent(_ request: MigrationRequest, retainingOriginal original: URL) async throws {
        try await ensureQuiescent(request)
    }
}

// Existing feature callers retain their API and log filename.
typealias MigrationLog = OperationLog


extension MigrationRecord {
    func validateExternalSDK(home: URL = MigrationCatalog.home) throws {
        guard let externalSDK else { return }
        let external = externalSDK.url
        guard request.profile == .androidSDK, request.application.bundleIdentifier == "com.google.android.studio",
              source.path == home.appendingPathComponent("Library/Android/sdk").path,
              external.path.hasPrefix(request.targetRoot.path + "/"), external.standardizedFileURL.path == external.path,
              external.resolvingSymlinksInPath().path == external.path,
              !external.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") }),
              sdkConfigurationHome?.path == home.path else { throw MigrationFailure("外置 SDK 恢复位置无效。") }
    }
}
