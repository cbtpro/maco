import Darwin
import Foundation

enum MigrationVerificationRole: String, Codable {
    case source, sourceViaLink, backup, data, original, restore
    func url(_ record: MigrationRecord) -> URL {
        switch self {
        case .source, .sourceViaLink: return record.source
        case .backup: return record.backup
        case .data: return record.destination
        case .original: return record.original
        case .restore: return record.restoreStaging
        }
    }
    static func allRoots(_ record: MigrationRecord) -> [String] {
        [Self.source, .backup, .data, .original, .restore].map { $0.url(record).path }
    }
    static func resolve(_ url: URL, record: MigrationRecord, follow: Bool = false) throws -> Self {
        if url == record.source { return follow ? .sourceViaLink : .source }
        for value: Self in [.backup, .data, .original, .restore] where value.url(record) == url { return value }
        throw MigrationFailure("后台任务参数无效。")
    }
}
struct MigrationVerificationJob: Codable {
    enum Operation: String, Codable { case baseline, verify, remaining }
    let operation: Operation
    let record: MigrationRecord
    let role: MigrationVerificationRole
}
struct MigrationVerificationStatus: Codable {
    var done = false
    var bytes: Int64 = 0
    var files = 0
    var manifestLength = 0 // Legacy field; large manifests are never transferred.
    var manifestReference: MigrationManifestIndex.Reference?
    var workerPID = getpid()
    var waiting = false
    var error: String?
}

enum MigrationVerificationAuthorization {
    static func validate(_ job: MigrationVerificationJob) throws {
        let record = job.record
        func authorize(_ location: MigrationLocation) throws {
            guard let bookmark = location.bookmark else { throw MigrationFailure("目录授权缺失，请重新选择目录。") }
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
            guard !stale, url.standardizedFileURL.path == location.path,
                  url.resolvingSymlinksInPath().path == location.path else { throw MigrationFailure("目录位置或授权已变化，请重新选择目录。") }
        }
        if let policy = record.request.performancePolicy {
            guard policy.sourceVolumeID == record.sourceVolumeID, policy.targetVolumeID == record.targetVolumeID else { throw MigrationFailure("后台任务参数无效。") }
        }
        try authorize(record.request.sourceParent); try authorize(record.request.targetRoot)
        guard record.source.standardizedFileURL.path == record.source.path,
              record.source.deletingLastPathComponent().path == record.request.sourceParent.path,
              record.request.directoryName == record.source.lastPathComponent,
              record.transaction.resolvingSymlinksInPath().path == record.transaction.path else { throw MigrationFailure("后台任务参数无效。") }
        let allowed = record.request.profile == .generic
            ? MigrationCatalog.defaultSourceAllowed(record.source) && !record.source.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") })
            : MigrationCatalog.permits(record.request.profile, bundleIdentifier: record.request.application.bundleIdentifier, source: record.source)
        let sourceVolume = try LocalMigrationVolumes().volume(at: record.request.sourceParent.url)
        let targetVolume = try LocalMigrationVolumes().volume(at: record.request.targetRoot.url)
        guard allowed, sourceVolume.id == record.sourceVolumeID, sourceVolume.isInternal, sourceVolume.isLocal,
              targetVolume.id == record.targetVolumeID, targetVolume.isAppleFormat, !targetVolume.isInternal,
              targetVolume.isLocal, !targetVolume.isReadOnly else { throw MigrationFailure("后台任务参数无效。") }
        if let external = record.externalSDK {
            try record.validateExternalSDK()
            try authorize(external)
            guard [.data, .restore, .source].contains(job.role) else { throw MigrationFailure("后台任务参数无效。") }
        }
        let source = record.source.resolvingSymlinksInPath().path
        guard source == record.source.path || source == record.destination.path else { throw MigrationFailure("后台任务参数无效。") }
        let root = job.role.url(record)
        if job.role == .sourceViaLink {
            guard source == record.destination.path,
                  try FileManager.default.destinationOfSymbolicLink(atPath: record.source.path) == record.destination.path,
                  record.destination.resolvingSymlinksInPath().path == record.destination.path else { throw MigrationFailure("后台任务参数无效。") }
        } else {
            guard root.resolvingSymlinksInPath().path == root.path else { throw MigrationFailure("后台任务参数无效。") }
        }
    }
}

/// One authenticated XPC connection owns one immutable baseline across all verification stages.
/// Only a small sealed-index reference crosses XPC; every stage streams the same baseline.
final class MigrationVerificationSession {
    private let record: MigrationRecord
    private let budget: MigrationWorkBudget
    private let check: () throws -> Void
    private let closeLock = NSLock()
    private var closed = false
    #if MACO_TEST_HOST
    private var local: MigrationManifest?
    #else
    private let connection: NSXPCConnection
    private var pauseObserver: UUID?
    #endif
    private init(record: MigrationRecord, budget: MigrationWorkBudget, check: @escaping () throws -> Void) {
        self.record = record; self.budget = budget; self.check = check
        #if !MACO_TEST_HOST
        connection = NSXPCConnection(serviceName: Bundle.main.bundleIdentifier! + ".migration-helper")
        connection.remoteObjectInterface = NSXPCInterface(with: MacoHelperXPC.self)
        connection.resume()
        pauseObserver = budget.control?.observePause { [weak self] value in
            (self?.connection.remoteObjectProxy as? MacoHelperXPC)?.setVerificationPaused(value)
        }
        #endif
    }
    func close() {
        closeLock.lock(); let wasClosed = closed; closed = true; closeLock.unlock()
        guard !wasClosed else { return }
        #if !MACO_TEST_HOST
        if let pauseObserver { budget.control?.removePauseObserver(pauseObserver); self.pauseObserver = nil }
        (connection.remoteObjectProxy as? MacoHelperXPC)?.cancelVerification()
        connection.invalidate()
        #endif
    }
    deinit { close() }
    static func open(_ url: URL, record: MigrationRecord, budget: MigrationWorkBudget,
                     progress: @escaping (Int64, Int) -> Void, check: @escaping () throws -> Void) async throws -> (MigrationManifest, MigrationVerificationSession) {
        let session = MigrationVerificationSession(record: record, budget: budget, check: check)
        do {
            #if MACO_TEST_HOST
            let value = try MigrationManifest.baseline(url, record: record, budget: budget, progress: progress, check: check)
            session.local = value
            #else
            let role = try MigrationVerificationRole.resolve(url, record: record)
            let status = try await session.run(.baseline, role: role, progress: progress)
            guard let reference = status.manifestReference else { throw MigrationFailure("后台辅助进程没有返回落盘清单，请更新完整 Maco 安装包。") }
            let value = try MigrationManifest.open(reference, record: record)
            #endif
            return (value, session)
        } catch { session.close(); throw error }
    }
    func verify(_ url: URL, follow: Bool = false, remaining: Bool = false, progress: @escaping (Int64, Int) -> Void) async throws {
        #if MACO_TEST_HOST
        guard let local else { throw MigrationFailure("后台任务参数无效。") }
        if remaining { try local.verifyRemainingOriginal(url, budget: budget, progress: progress, check: check) }
        else { try local.verify(url, budget: budget, followRootLink: follow, progress: progress, check: check) }
        #else
        let role = try MigrationVerificationRole.resolve(url, record: record, follow: follow)
        _ = try await run(remaining ? .remaining : .verify, role: role, progress: progress)
        #endif
    }
    #if !MACO_TEST_HOST
    private func run(_ operation: MigrationVerificationJob.Operation, role: MigrationVerificationRole,
                     progress: @escaping (Int64, Int) -> Void) async throws -> MigrationVerificationStatus {
        try await SandboxDirectoryGrantClient.authorize(connection, additional: [record.request.sourceParent, record.request.targetRoot] + (record.externalSDK.map { [$0] } ?? []))
        let data = try JSONEncoder().encode(MigrationVerificationJob(operation: operation, record: record, role: role))
        let error: String? = try await rpc { $0.startVerification(data, reply: $1) }
        if let error { throw MigrationFailure(message: error) }
        var logged = false; var waiting = false
        while true {
            try check()
            let data: Data? = try await rpc { $0.verificationStatus(reply: $1) }
            guard let data else { throw MigrationFailure("后台辅助进程未返回状态。") }
            let status = try JSONDecoder().decode(MigrationVerificationStatus.self, from: data)
            if !logged {
                MigrationLog.shared.write("background.verification_started", fields: ["operation": operation.rawValue, "role": role.rawValue, "workerPID": status.workerPID]); logged = true
            }
            if status.waiting != waiting { waiting = status.waiting; budget.waiting(waiting) }
            progress(status.bytes, status.files)
            if let error = status.error { throw MigrationFailure(message: error) }
            if status.done {
                if waiting { budget.waiting(false) }
                MigrationLog.shared.write("background.verification_completed", fields: ["operation": operation.rawValue, "role": role.rawValue])
                return status
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
    }
    private func rpc<Value>(_ invoke: @escaping (MacoHelperXPC, @escaping (Value) -> Void) -> Void) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            let once = VerificationReply(continuation)
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ once.finish(.failure($0)) }) as? MacoHelperXPC else {
                once.finish(.failure(MigrationFailure("无法连接后台辅助进程。"))); return
            }
            invoke(proxy) { once.finish(.success($0)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { once.finish(.failure(MigrationFailure("后台辅助进程响应超时。"))) }
        }
    }
    #endif
}
#if !MACO_TEST_HOST
private final class VerificationReply<Value> {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    init(_ value: CheckedContinuation<Value, Error>) { continuation = value }
    func finish(_ result: Result<Value, Error>) { lock.lock(); let current = continuation; continuation = nil; lock.unlock(); current?.resume(with: result) }
}
#endif
