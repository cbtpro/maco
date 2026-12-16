import Darwin
import Foundation

final class MigrationVerificationService {
    private let clientPID: Int32
    private let lock = NSLock()
    private let cancellation = MigrationCancellation()
    private var status = MigrationVerificationStatus()
    private var busy = false
    private var baseline: MigrationManifest?
    private var bound: MigrationRecord?
    init(clientPID: Int32) { self.clientPID = clientPID }
    func cancel() { cancellation.cancel() }
    func setPaused(_ paused: Bool) { cancellation.setPaused(paused) }
    func snapshot() -> Data? { lock.lock(); defer { lock.unlock() }; return try? JSONEncoder().encode(status) }
    func chunk(_ offset: Int) -> Data? { nil } // Retained XPC selector, no manifest payload.
    func start(_ data: Data) throws {
        guard data.count <= 1024 * 1024 else { throw MigrationFailure("后台任务参数无效。") }
        let job = try JSONDecoder().decode(MigrationVerificationJob.self, from: data)
        let directoryLease = try SandboxDirectoryGrants.acquire()
        try MigrationVerificationAuthorization.validate(job)
        lock.lock(); defer { lock.unlock() }
        guard !busy else { throw MigrationFailure("已有迁移任务正在运行。") }
        if job.operation == .baseline {
            guard baseline == nil, bound == nil else { throw MigrationFailure("后台任务参数无效。") }
            bound = job.record
        } else {
            guard let bound, baseline != nil, bound.id == job.record.id, bound.request == job.record.request,
                  bound.sourceVolumeID == job.record.sourceVolumeID, bound.targetVolumeID == job.record.targetVolumeID else { throw MigrationFailure("后台任务参数无效。") }
        }
        status = .init(); busy = true
        DispatchQueue.global(qos: .utility).async { [self] in
            defer { withExtendedLifetime(directoryLease) {} }
            do {
                let lease = try MigrationOperationLease.acquire(); defer { withExtendedLifetime(lease) {} }
                let budget = MigrationWorkBudget(limits: job.record.request.performancePolicy?.limits ?? .balanced, sample: { try MigrationWorkBudget.systemSample(including: self.clientPID) }, cancel: cancellation.check)
                budget.control = cancellation
                budget.waiting = { [self] value in lock.lock(); status.waiting = value; lock.unlock() }
                let root = job.role.url(job.record)
                if job.operation == .baseline {
                    let value = try MigrationManifest.baseline(root, record: job.record, budget: budget, progress: update, check: cancellation.check)
                    try budget.check()
                    let reference = try value.index.reference()
                    lock.lock(); baseline = value; status.manifestReference = reference; lock.unlock()
                } else {
                    lock.lock(); let value = baseline; lock.unlock()
                    guard let value else { throw MigrationFailure("后台任务参数无效。") }
                    if job.operation == .remaining {
                        try value.verifyRemainingOriginal(root, budget: budget, progress: update, check: cancellation.check)
                    } else {
                        try value.verify(root, budget: budget, followRootLink: job.role == .sourceViaLink, progress: update, check: cancellation.check)
                    }
                }
                lock.lock(); status.done = true; busy = false; lock.unlock()
            } catch {
                lock.lock(); status.error = error.localizedDescription; status.done = true; busy = false; lock.unlock()
            }
        }
    }
    private func update(_ bytes: Int64, _ files: Int) { lock.lock(); status.bytes = bytes; status.files = files; lock.unlock() }
}
