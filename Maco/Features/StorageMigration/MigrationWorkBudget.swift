import Darwin
import Dispatch
import Foundation
import CoreGraphics

/// Read-only session probe. Unknown/headless sessions retain normal I/O error handling.
enum MigrationSessionState {
    static var isLocked: Bool {
        #if MACO_TEST_HOST
        return false
        #else
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if (session[kCGSessionOnConsoleKey as String] as? Bool) == false { return true }
        // This optional field is present on the supported macOS host; never assume it exists.
        return (session["CGSSessionScreenIsLocked"] as? Bool) == true
        #endif
    }
}

struct MigrationResourceLimits: Equatable {
    var cpuFraction = 1.0 // One core; cooperative target, not all available cores.
    var memoryBytes: UInt64 = 2 * 1024 * 1024 * 1024
    var manifestBytesOverride: Int?
    // Legacy override remains compatible; disk indexes enforce a per-row cap.
    // Process-wide memory protection remains independent of inventory length.
    var manifestBytes: Int {
        get { max(0, min(manifestBytesOverride ?? Int(memoryBytes / 4), Int(memoryBytes / 4), 512 * 1024 * 1024)) }
        set { manifestBytesOverride = newValue }
    }
    var bytesPerSecond: Double = 256 * 1024 * 1024
    var entriesPerSecond: Double = 20_000
    var copyWorkers = 1
    var archiveThreads = 1
    static let balanced = MigrationResourceLimits()
    // Retained for source compatibility with test and worker configuration call sites.
    static let conservative = balanced
}

struct MigrationResourceSample {
    let cpuSeconds: Double
    let memoryBytes: UInt64
    let underPressure: Bool
    let critical: Bool
    var memoryWarning = false
    var workerMemoryBytes: UInt64 = 0
    var clientMemoryBytes: UInt64 = 0
}

/// Bounded rolling CPU credit shared by cooperative work and owned subprocesses.
/// No idle-credit burst, unbounded debt or "CPU wait means failure" timeout.
struct MigrationCPUThrottle {
    private var previous: (wall: Double, cpu: Double)?
    private(set) var credit = 0.0
    mutating func reset() { previous = nil; credit = 0 }
    mutating func update(wall: Double, cpu: Double, fraction: Double, ignoringCPU: Bool = false) -> Double {
        let rate = max(0.01, fraction)
        if let previous {
            let elapsed = max(0, wall - previous.wall)
            let used = ignoringCPU ? 0 : max(0, cpu - previous.cpu)
            credit = max(-rate * 0.5, min(rate * 0.1, credit + elapsed * rate - used))
        }
        previous = (wall, cpu)
        return max(0, -credit) / rate
    }
}

/// Each engine operation owns a budget. All long loops check it between bounded units of work.
/// This is cooperative throttling, not an OS reservation or a claim that macOS cannot stall.
final class MigrationWorkBudget {
    var control: MigrationCancellation?
    private let workLock = NSRecursiveLock()
    private var observedPauseDuration: TimeInterval = 0
    let limits: MigrationResourceLimits
    private let sample: () throws -> MigrationResourceSample
    private let now: () -> Double
    private let sleep: (Double) -> Void
    private let cancel: () throws -> Void
    private let sessionLocked: () -> Bool
    private var lastLockCheck = -Double.infinity
    private var cachedLocked = false
    var waiting: (Bool) -> Void = { _ in }
    private var start: Double
    private var cpuThrottle = MigrationCPUThrottle()
    private var nextIO: Double
    private var hasIO = false
    private var nextEntry: Double
    private var lastSample = -Double.infinity
    private var cachedSample: MigrationResourceSample?
    private var source: DispatchSourceMemoryPressure?
    private let pressureLock = NSLock()
    private var memoryPressure = false
    private var memoryCritical = false

    init(limits: MigrationResourceLimits = .balanced,
         sample: (() throws -> MigrationResourceSample)? = nil,
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
         sleep: @escaping (Double) -> Void = { Thread.sleep(forTimeInterval: $0) },
         cancel: @escaping () throws -> Void = {},
         sessionLocked: @escaping () -> Bool = { MigrationSessionState.isLocked }) {
        self.limits = limits; self.now = now; self.sleep = sleep; self.cancel = cancel; self.sessionLocked = sessionLocked
        start = now(); nextIO = start; nextEntry = start
        self.sample = sample ?? { try Self.systemSample() }
        MigrationLog.shared.write("resource.budget", fields: ["cpuCores": limits.cpuFraction,
            "memoryBytes": limits.memoryBytes, "manifestBytes": limits.manifestBytes, "bytesPerSecond": limits.bytesPerSecond,
            "entriesPerSecond": limits.entriesPerSecond, "cpuYieldSeconds": 0.5])
        if sample == nil {
            let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: DispatchQueue.global(qos: .utility))
            source.setEventHandler { [weak self] in
                guard let self, let source = self.source else { return }
                self.pressureLock.lock()
                self.memoryPressure = source.data.contains(.warning) || source.data.contains(.critical)
                self.memoryCritical = source.data.contains(.critical)
                self.pressureLock.unlock()
            }
            self.source = source; source.resume()
        }
    }
    deinit { source?.cancel() }
    var hasMemoryPressure: Bool { pressureLock.lock(); defer { pressureLock.unlock() }; return memoryPressure || memoryCritical }
    var hasCriticalMemoryPressure: Bool { pressureLock.lock(); defer { pressureLock.unlock() }; return memoryCritical }

    func effectiveLimits(for value: MigrationResourceSample) -> MigrationResourceLimits {
        var result = limits
        if value.underPressure || value.memoryWarning || hasMemoryPressure {
            result.cpuFraction = min(result.cpuFraction, 0.50)
            result.bytesPerSecond = min(result.bytesPerSecond, 64 * 1024 * 1024)
            result.entriesPerSecond = min(result.entriesPerSecond, 10_000)
        }
        return result
    }

    private func enforceSafety(_ value: MigrationResourceSample) throws {
        guard value.memoryBytes < effectiveLimits(for: value).memoryBytes else {
            MigrationLog.shared.write("resource.memory_limit", fields: ["usedBytes": value.memoryBytes, "limitBytes": effectiveLimits(for: value).memoryBytes, "workerPID": getpid(), "workerBytes": value.workerMemoryBytes, "clientBytes": value.clientMemoryBytes])
            throw MigrationFailure("迁移内存达到安全上限（当前 \(value.memoryBytes / 1024 / 1024) MiB，上限 \(effectiveLimits(for: value).memoryBytes / 1024 / 1024) MiB），已停止并保留有效数据。")
        }
        pressureLock.lock(); let critical = memoryCritical; pressureLock.unlock()
        guard !value.critical, !critical else { throw MigrationFailure("系统内存或温度压力过高，迁移已安全停止。") }
    }

    /// Also used after a permission syscall races the session-lock transition.
    @discardableResult func waitForSessionUnlock(force: Bool = true) throws -> TimeInterval {
        workLock.lock(); defer { workLock.unlock() }
        if force || now() - lastLockCheck >= 0.05 {
            cachedLocked = sessionLocked(); lastLockCheck = now()
        }
        guard cachedLocked else { return 0 }
        let began = now()
        waiting(true)
        MigrationLog.shared.write("resource.session_locked", fields: ["workerPID": getpid()])
        defer { waiting(false) }
        var heartbeat = began
        repeat {
            try cancel()
            try enforceSafety(sample())
            if now() - heartbeat >= 1 { waiting(true); heartbeat = now() }
            sleep(0.2)
        } while sessionLocked()
        cachedLocked = false; lastLockCheck = now()
        cpuThrottle.reset(); lastSample = -Double.infinity; cachedSample = nil
        hasIO = false; nextIO = now(); nextEntry = now()
        observedPauseDuration = control?.totalPaused ?? 0
        let elapsed = max(0, now() - began)
        MigrationLog.shared.write("resource.session_unlocked", fields: ["workerPID": getpid(), "waitSeconds": elapsed])
        return elapsed
    }

    /// A failed POSIX syscall has not consumed bytes. Retry only a lock-related denial,
    /// at the same descriptor offset; ordinary permission and I/O errors still fail closed.
    func performIO<T: SignedInteger>(_ body: () -> T) throws -> T {
        while true {
            try check()
            let result = body(), code = errno
            if result < 0, code == EPERM || code == EACCES, try waitForSessionUnlock() > 0 { continue }
            errno = code
            return result
        }
    }

    func check(bytes: Int = 0, entry: Bool = false) throws {
        workLock.lock(); defer { workLock.unlock() }
        try cancel()
        _ = synchronizePause()
        _ = try waitForSessionUnlock(force: false)
        var didWait = false
        var deadline = now()
        let rate: MigrationResourceLimits
        if let cachedSample { rate = effectiveLimits(for: cachedSample) }
        else { let value = try sample(); cachedSample = value; rate = effectiveLimits(for: value) }
        if bytes > 0 {
            // macOS can coalesce a submillisecond sleep into a much longer wait.
            // Carry at most 50 ms of scheduling credit across chunks instead of
            // discarding every oversleep and sleeping again for each small file.
            // The first chunk, and the first chunk after a pause, has no credit.
            let anchor = hasIO ? max(nextIO, deadline - 0.05) : deadline
            nextIO = anchor + Double(bytes) / max(1, rate.bytesPerSecond)
            hasIO = true
            deadline = max(deadline, nextIO)
        }
        if entry {
            // Keep at most 32 entries of scheduler credit. Sleeping for every tiny entry
            // can oversleep by milliseconds and turn a metadata scan into a long wait.
            let entryRate = max(1, rate.entriesPerSecond)
            nextEntry = max(nextEntry, now() - 32 / entryRate) + 1 / entryRate
            deadline = max(deadline, nextEntry)
        }
        repeat {
            try cancel()
            deadline += synchronizePause()
            deadline += try waitForSessionUnlock(force: false)
            let time = now()
            if time - lastSample >= 0.05 {
                let value = try sample()
                cachedSample = value
                lastSample = time
                let effective = effectiveLimits(for: value)
                try enforceSafety(value)
                // Noncritical pressure lowers throughput; it must not extend the deadline
                // forever. Critical temperature/memory pressure still stops above.
                // While yielding, process-wide CPU can belong to UI/background work. Do not
                // charge that time back to this operation, or its debt can never be repaid.
                let delay = cpuThrottle.update(wall: time, cpu: value.cpuSeconds,
                                               fraction: effective.cpuFraction, ignoringCPU: didWait)
                deadline = max(deadline, time + delay)
            }
            // Ordinary throttling is a scheduling pause, never a transfer failure.
            // Memory limits, critical pressure and cancellation are still checked above.
            if deadline <= now() { break }
            didWait = true
            sleep(min(0.05, deadline - now()))
        } while true
    }

    private func synchronizePause() -> TimeInterval {
        let paused = control?.totalPaused ?? 0
        let delta = max(0, paused - observedPauseDuration)
        if delta > 0 {
            cpuThrottle.reset(); lastSample = -Double.infinity
            hasIO = false; nextIO = now()
            observedPauseDuration = paused
        }
        return delta
    }

    func resourceSample() throws -> MigrationResourceSample { try sample() }

    static func processCPUSeconds(_ info: proc_taskinfo) throws -> Double {
        var timebase = mach_timebase_info_data_t()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom > 0 else { throw POSIXError(.EIO) }
        // PROC_PIDTASKINFO reports Mach absolute-time ticks, not nanoseconds, on Apple silicon.
        return (Double(info.pti_total_user) + Double(info.pti_total_system)) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    }

    static func systemSample(including clientPID: Int32? = nil) throws -> MigrationResourceSample {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw POSIXError(.EIO) }
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { throw MigrationFailure("无法检查迁移内存占用，已停止迁移。") }
        var load = 0.0
        _ = getloadavg(&load, 1)
        let heat = ProcessInfo.processInfo.thermalState
        var pressureLevel: Int32 = 0
        var pressureSize = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &pressureLevel, &pressureSize, nil, 0) == 0 else { throw MigrationFailure("无法检查系统内存压力，已停止迁移。") }
        let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        var clientMemory: UInt64 = 0
        if let clientPID {
            var client = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &client) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(clientPID, RUSAGE_INFO_V4, $0) }
            }
            guard result == 0 else { throw MigrationFailure("无法检查迁移内存占用，已停止迁移。") }
            // Use the same physical-footprint metric for both processes; only worker CPU is throttled.
            clientMemory = client.ri_phys_footprint
        }
        return .init(cpuSeconds: cpu, memoryBytes: info.phys_footprint + clientMemory,
                     underPressure: heat == .serious || load > Double(ProcessInfo.processInfo.activeProcessorCount * 4),
                     critical: heat == .critical || pressureLevel >= 4, memoryWarning: pressureLevel == 2, workerMemoryBytes: info.phys_footprint, clientMemoryBytes: clientMemory)
    }
}

/// Prevents different engine instances from running large trees concurrently. The disk lease also
/// prevents another Maco process from migrating to the same external destination at the same time.
final class MigrationOperationLease {
    private static let mutex = NSLock()
    private static var active = false
    private var descriptor: Int32 = -1
    static func acquire() throws -> MigrationOperationLease {
        mutex.lock(); defer { mutex.unlock() }
        guard !active else { throw MigrationFailure("已有迁移任务正在运行。") }
        active = true
        return MigrationOperationLease()
    }
    func lockDisk(_ root: URL) throws {
        let path = root.appendingPathComponent(".maco-migration.lock").path
        descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw MigrationFailure("无法锁定迁移目标磁盘，已停止迁移。") }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw MigrationFailure("已有迁移任务正在运行。") }
    }
    deinit {
        if descriptor >= 0 { _ = flock(descriptor, LOCK_UN); close(descriptor) }
        Self.mutex.lock(); Self.active = false; Self.mutex.unlock()
    }
}
