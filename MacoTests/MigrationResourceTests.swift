import Foundation
import Darwin
import XCTest
@testable import Maco

extension MigrationWorkBudget {
    static func testing(cancel: @escaping () throws -> Void = {}) -> MigrationWorkBudget {
        var limits = MigrationResourceLimits.conservative
        limits.entriesPerSecond = 1e12; limits.bytesPerSecond = 1e15
        return MigrationWorkBudget(limits: limits, sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false) }, sleep: { _ in }, cancel: cancel)
    }
}

final class MigrationResourceTests: XCTestCase {
    func testSmallIOChunksCarryBoundedSchedulerOversleepCredit() throws {
        var time = 0.0
        let budget = MigrationWorkBudget(sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false) }, now: { time }, sleep: { time += max($0, 0.05) })
        for _ in 0..<1_024 { try budget.check(bytes: 64 * 1_024) }
        // 64 MiB at 256 MiB/s should take about 250 ms, even with a 50 ms timer.
        // Sleeping independently for every chunk would instead take 51 seconds.
        XCTAssertGreaterThanOrEqual(time, 0.25 - 0.001)
        XCTAssertLessThanOrEqual(time, 0.31)
    }

    func testIOCreditAfterIdleIsLimitedToFiftyMilliseconds() throws {
        var time = 0.0
        var limits = MigrationResourceLimits.balanced; limits.bytesPerSecond = 1_024 * 1_024
        let budget = MigrationWorkBudget(limits: limits, sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false) }, now: { time }, sleep: { time += $0 })
        try budget.check(bytes: 1_024 * 1_024)
        XCTAssertEqual(time, 1, accuracy: 0.001)
        time = 1_000
        try budget.check(bytes: 1_024 * 1_024)
        XCTAssertEqual(time, 1_000.95, accuracy: 0.001)
    }

    func testResumeDoesNotBankIOCreditFromPausedTime() throws {
        var time = 0.0
        var limits = MigrationResourceLimits.balanced; limits.bytesPerSecond = 1_024 * 1_024
        let control = MigrationCancellation(now: { time })
        let budget = MigrationWorkBudget(limits: limits, sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false) }, now: { time }, sleep: { time += $0 })
        budget.control = control
        try budget.check(bytes: 1_024 * 1_024)
        control.setPaused(true); time += 100; control.setPaused(false)
        try budget.check(bytes: 1_024 * 1_024)
        XCTAssertEqual(time, 102, accuracy: 0.001)
    }

    func testMetadataRateSurvivesSchedulerOversleepWithoutUnboundedBurst() throws {
        var time = 0.0
        var limits = MigrationResourceLimits.balanced; limits.entriesPerSecond = 4_000
        let budget = MigrationWorkBudget(limits: limits, sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false) }, now: { time }, sleep: { time += max($0, 0.001) })
        for _ in 0..<1_000 { try budget.check(entry: true) }
        XCTAssertGreaterThanOrEqual(time, 968.0 / 4_000)
        XCTAssertLessThan(time, 0.27)
    }

    func testMetadataLoopDoesNotSampleKernelResourcesForEveryEntry() throws {
        var time = 0.0, samples = 0
        let budget = MigrationWorkBudget(sample: {
            samples += 1
            return .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false)
        }, now: { time }, sleep: { time += $0 })
        for _ in 0..<1_000 { try budget.check(entry: true) }
        XCTAssertLessThan(samples, 20)
        XCTAssertGreaterThan(samples, 1)
    }

    func testClientMemoryAccountingDoesNotAlsoChargeClientCPU() throws {
        var usage = rusage()
        XCTAssertEqual(getrusage(RUSAGE_SELF, &usage), 0)
        let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        let sample = try MigrationWorkBudget.systemSample(including: getpid())
        XCTAssertEqual(sample.cpuSeconds, cpu, accuracy: 0.02)
    }

    func testPauseBlocksWorkAndContinueAndCancelReleaseIt() throws {
        let control = MigrationCancellation()
        let done = DispatchSemaphore(value: 0)
        control.setPaused(true)
        DispatchQueue.global().async { try? control.check(); done.signal() }
        XCTAssertEqual(done.wait(timeout: .now() + 0.05), .timedOut)
        control.setPaused(false)
        XCTAssertEqual(done.wait(timeout: .now() + 1), .success)
        control.setPaused(true)
        DispatchQueue.global().async { try? control.check(); done.signal() }
        XCTAssertEqual(done.wait(timeout: .now() + 0.05), .timedOut)
        control.cancel()
        XCTAssertEqual(done.wait(timeout: .now() + 1), .success)
        XCTAssertThrowsError(try control.check())
    }

    func testLongPauseDoesNotTriggerResourceStallTimeoutOrAccumulateCPUCredit() throws {
        var time = 0.0, cpu = 0.0
        var didPause = false
        let control = MigrationCancellation(now: { time })
        let budget = MigrationWorkBudget(sample: { .init(cpuSeconds: cpu, memoryBytes: 0, underPressure: false, critical: false) }, now: { time }, sleep: { duration in
            if !didPause {
                didPause = true; control.setPaused(true); time += 100; control.setPaused(false)
            }
            time += duration
        })
        budget.control = control
        try budget.check()
        cpu = 0.1; time = 0.1
        XCTAssertNoThrow(try budget.check(bytes: 1024))
        XCTAssertTrue(didPause)
        XCTAssertEqual(control.totalPaused, 100, accuracy: 0.001)
    }

    func testStageProgressIncludesSequenceAndUncertainStageStaysIndeterminate() {
        let request = MigrationRequest(application: .init(name: "Test", bundleIdentifier: "example", path: ""), sourceParent: .init(path: "/source", bookmark: nil), directoryName: "data", targetRoot: .init(path: "/target", bookmark: nil))
        let record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "a", targetVolumeID: "b", createdAt: Date(), phase: .copying)
        var value: MigrationWorkProgress?
        let stages = MigrationStages.migrate(archive: false)
        XCTAssertEqual(stages.count, 14)
        XCTAssertEqual(MigrationStages.migrate(archive: true).count, 15)
        XCTAssertEqual(MigrationStages.docker(archive: false).count, 6)
        let reporter = MigrationProgressReporter(record: record, stages: stages) { value = $0.workProgress }
        reporter.begin(record, "copy", index: 5, count: 14, bytes: 100, files: 10)
        reporter.update(bytes: 50, files: 5); reporter.waiting(true)
        XCTAssertEqual(value?.stageIndex, 5)
        XCTAssertEqual(value?.stages?.dropFirst(6).count, 8)
        XCTAssertEqual(value?.stageFraction, 0.5)
        reporter.begin(record, "switch", index: 9, count: 14, bytes: nil, files: nil)
        XCTAssertNil(value?.stageFraction)
    }

    func testOperationLogIsReadableAndRotatesWithinBound() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let logger = MigrationLog(directory: root, maximumBytes: 1)
        XCTAssertTrue(logger.write("started", fields: ["files": 7]))
        XCTAssertTrue(logger.write("failed", fields: ["message": "fixture error"]))
        let row = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: logger.url)) as? [String: Any])
        XCTAssertEqual(row["event"] as? String, "failed")
        XCTAssertEqual(row["message"] as? String, "fixture error")
        XCTAssertNotNil(row["timestamp"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: logger.url.appendingPathExtension("1").path))
    }

    func testMetadataMeasurementIgnoresFinderMetadataAndDoesNotFollowLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 25).write(to: root.appendingPathComponent("nested/data"))
        try Data(repeating: 1, count: 100).write(to: root.appendingPathComponent("nested/.DS_Store"))
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("link").path, withDestinationPath: root.path)
        var updates: [(Int64, Int)] = []
        let result = try MigrationManifest.measure(root, budget: .testing(), progress: { updates.append(($0, $1)) }, check: {})
        XCTAssertEqual(result.bytes, 25)
        XCTAssertEqual(result.fileCount, 2)
        XCTAssertEqual(result.ignoredMetadataCount, 1)
        XCTAssertEqual(updates.last?.0, 25)
        XCTAssertThrowsError(try MigrationManifest.measure(root, budget: .testing(), progress: { _, _ in }, check: { throw CancellationError() }))
    }

    func testPreflightRejectsUnreadableFileWithItsPathButDiscoveryCanMeasure() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("protected-model")
        try Data("original".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            try? FileManager.default.removeItem(at: root)
        }
        XCTAssertEqual(try MigrationManifest.measure(root, budget: .testing(), progress: { _, _ in }, check: {}).bytes, 8)
        XCTAssertThrowsError(try MigrationManifest.measure(root, requireReadableFiles: true, budget: .testing(), progress: { _, _ in }, check: {})) { error in
            XCTAssertTrue(error.localizedDescription.contains(file.path))
            XCTAssertTrue(error.localizedDescription.contains("原始数据未移动"))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testMeasurementReportsLogicalAndAllocatedSizesWithoutHashingSparseContent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = root.appendingPathComponent("sparse")
        FileManager.default.createFile(atPath: path.path, contents: nil)
        let handle = try FileHandle(forWritingTo: path)
        try handle.truncate(atOffset: 64 * 1024 * 1024); try handle.close()
        let measured = try MigrationManifest.measure(root, budget: .testing(), progress: { _, _ in }, check: {})
        XCTAssertEqual(measured.bytes, 64 * 1024 * 1024)
        XCTAssertLessThan(measured.allocatedBytes, measured.bytes)
    }

    func testPersistentNoncriticalPressureSlowsDownWithoutWaitingForever() throws {
        var time = 0.0
        let budget = MigrationWorkBudget(sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: true, critical: false) }, now: { time }, sleep: { time += $0 }, cancel: {
            if time > 2 { throw CancellationError() }
        })
        try budget.check(bytes: 1024 * 1024)
        XCTAssertLessThan(time, 1)
        XCTAssertEqual(budget.effectiveLimits(for: .init(cpuSeconds: 0, memoryBytes: 0, underPressure: true, critical: false)).cpuFraction, 0.5)
    }

    func testMemoryWarningLowersBudgetsAndCriticalPressureStillStops() throws {
        var time = 0.0
        var critical = false
        let budget = MigrationWorkBudget(sample: { .init(cpuSeconds: 0, memoryBytes: 128 * 1024 * 1024, underPressure: false, critical: critical, memoryWarning: true) }, now: { time }, sleep: { time += $0 })
        try budget.check(bytes: 16 * 1024 * 1024)
        XCTAssertGreaterThanOrEqual(time, 0.25)
        let limits = budget.effectiveLimits(for: .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false, memoryWarning: true))
        XCTAssertEqual(limits.cpuFraction, 0.5)
        XCTAssertEqual(limits.memoryBytes, 2 * 1024 * 1024 * 1024)
        critical = true; time += 1
        XCTAssertThrowsError(try budget.check())
        let tooLarge = MigrationWorkBudget(sample: { .init(cpuSeconds: 0, memoryBytes: 2 * 1024 * 1024 * 1024, underPressure: false, critical: false, memoryWarning: true) })
        XCTAssertThrowsError(try tooLarge.check())
    }
    func testProcessCPUTimeUsesTheHostMachTimebase() throws {
        func procCPU() throws -> Double {
            var info = proc_taskinfo()
            XCTAssertEqual(proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size)), Int32(MemoryLayout<proc_taskinfo>.size))
            return try MigrationWorkBudget.processCPUSeconds(info)
        }
        // Compare independent kernel APIs on the real host; a nanosecond assumption on ARM
        // undercounts by roughly 42x and cannot satisfy this assertion.
        var usage = rusage()
        XCTAssertEqual(getrusage(RUSAGE_SELF, &usage), 0)
        let unixCPU = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        XCTAssertEqual(try procCPU(), unixCPU, accuracy: max(0.05, unixCPU * 0.05))
    }
    func testBudgetRepaysCPUAndIORateInsteadOfBusySpinning() throws {
        var time = 0.0, cpu = 0.0
        var slept = 0.0
        var limits = MigrationResourceLimits.conservative
        limits.bytesPerSecond = 1024; limits.cpuFraction = 0.25
        let budget = MigrationWorkBudget(limits: limits, sample: { .init(cpuSeconds: cpu, memoryBytes: 0, underPressure: false, critical: false) }, now: { time }, sleep: { seconds in slept += seconds; time += seconds })
        try budget.check()
        cpu = 0.1; time = 0.1
        try budget.check()
        XCTAssertGreaterThanOrEqual(time, 0.4 - 0.001)
        try budget.check(bytes: 1024)
        XCTAssertGreaterThanOrEqual(slept, 1.29)
    }

    func testMemoryCapCriticalPressureAndCancellationStopBeforeMoreWork() {
        let memory = MigrationWorkBudget(sample: { .init(cpuSeconds: 0, memoryBytes: 2 * 1024 * 1024 * 1024, underPressure: false, critical: false) })
        XCTAssertThrowsError(try memory.check())
        let pressure = MigrationWorkBudget(sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: true) })
        XCTAssertThrowsError(try pressure.check())
        let cancellation = MigrationCancellation(); cancellation.cancel()
        XCTAssertThrowsError(try MigrationWorkBudget.testing(cancel: cancellation.check).check())
    }

    func testIdleTimeCannotAccumulateCreditForAnUnboundedCPUBurst() throws {
        var time = 0.0, cpu = 0.0
        var limits = MigrationResourceLimits.balanced; limits.cpuFraction = 0.25
        let budget = MigrationWorkBudget(limits: limits, sample: { .init(cpuSeconds: cpu, memoryBytes: 0, underPressure: false, critical: false) }, now: { time }, sleep: { time += $0 })
        try budget.check()
        time = 100
        try budget.check()
        time = 100.1; cpu = 0.1
        try budget.check()
        XCTAssertGreaterThanOrEqual(time, 100.3 - 0.001)
    }

    func testOrdinaryPressureDoesNotBlockZeroByteWork() throws {
        var time = 0.0
        let budget = MigrationWorkBudget(sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: time < 40, critical: false) }, now: { time }, sleep: { time += $0 })
        var paused = false
        budget.waiting = { paused = $0 }
        XCTAssertNoThrow(try budget.check())
        XCTAssertFalse(paused)
        XCTAssertLessThan(time, 1)
    }

    func testCancellationStillStopsOrdinaryResourceWaiting() {
        var time = 0.0
        let budget = MigrationWorkBudget(sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: true, critical: false) }, now: { time }, sleep: { time += $0 }, cancel: {
            if time >= 5 { throw CancellationError() }
        })
        XCTAssertThrowsError(try budget.check(bytes: 1024 * 1024 * 1024))
        XCTAssertLessThan(time, 6)
    }

    func testOrdinaryCPUDebtDoesNotFailWhileOtherThreadsKeepUsingCPU() throws {
        var time = 0.0, burst = 0.0
        let budget = MigrationWorkBudget(sample: { .init(cpuSeconds: burst + time * 2, memoryBytes: 0, underPressure: false, critical: false) }, now: { time }, sleep: { time += $0 })
        try budget.check()
        burst = 2.457; time = 0.1
        XCTAssertNoThrow(try budget.check())
        XCTAssertGreaterThan(time, 0.1)
        XCTAssertLessThan(time, 1)
        for _ in 0..<100 { time += 0.06; XCTAssertNoThrow(try budget.check()) }
    }
    func testLongRateLimitedIOIsNotTreatedAsAThirtySecondFailure() throws {
        var time = 0.0
        var limits = MigrationResourceLimits.balanced; limits.bytesPerSecond = 1024
        let budget = MigrationWorkBudget(limits: limits, sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false) }, now: { time }, sleep: { time += $0 })
        XCTAssertNoThrow(try budget.check(bytes: 40 * 1024))
        XCTAssertGreaterThanOrEqual(time, 40)
    }
    func testBoundedWorkerThrottleRecoversAndDoesNotBankIdleBursts() {
        var throttle = MigrationCPUThrottle()
        XCTAssertEqual(throttle.update(wall: 0, cpu: 0, fraction: 1), 0)
        XCTAssertEqual(throttle.update(wall: 0.1, cpu: 10, fraction: 1), 0.5)
        XCTAssertEqual(throttle.update(wall: 0.6, cpu: 11, fraction: 1, ignoringCPU: true), 0, accuracy: 0.0001)
        XCTAssertEqual(throttle.update(wall: 100, cpu: 11, fraction: 1), 0)
        XCTAssertLessThanOrEqual(throttle.credit, 0.1)
        throttle.reset()
        XCTAssertEqual(throttle.credit, 0)
    }
    func testCriticalPressureAndCancellationStillInterruptCPUYield() {
        var time = 0.0, burst = 0.0
        let budget = MigrationWorkBudget(sample: { .init(cpuSeconds: burst, memoryBytes: 0, underPressure: false, critical: time >= 0.2) }, now: { time }, sleep: { time += $0 })
        XCTAssertNoThrow(try budget.check())
        time = 0.1; burst = 10
        XCTAssertThrowsError(try budget.check())
        XCTAssertLessThan(time, 1)
        time = 0; burst = 0
        let cancelBudget = MigrationWorkBudget(sample: { .init(cpuSeconds: burst, memoryBytes: 0, underPressure: false, critical: false) }, now: { time }, sleep: { time += $0 }, cancel: { if time >= 0.2 { throw CancellationError() } })
        XCTAssertNoThrow(try cancelBudget.check())
        time = 0.1; burst = 10
        XCTAssertThrowsError(try cancelBudget.check())
    }
    func testBalancedDefaultAllowsUsefulThroughputAndWarningDoesNotLowerMemoryCeiling() {
        let limits = MigrationResourceLimits.balanced
        XCTAssertEqual(limits.cpuFraction, 1)
        XCTAssertEqual(limits.bytesPerSecond, 256 * 1024 * 1024)
        XCTAssertEqual(limits.memoryBytes, 2 * 1024 * 1024 * 1024)
        let budget = MigrationWorkBudget(limits: limits, sample: { .init(cpuSeconds: 0, memoryBytes: 600 * 1024 * 1024, underPressure: false, critical: false, memoryWarning: true) })
        XCTAssertNoThrow(try budget.check())
    }

    func testGlobalLeaseRejectsOtherEnginesAndReleasesOnFailure() throws {
        var lease: MigrationOperationLease? = try .acquire()
        XCTAssertThrowsError(try MigrationOperationLease.acquire())
        withExtendedLifetime(lease) {}
        lease = nil
        let next = try MigrationOperationLease.acquire()
        withExtendedLifetime(next) {}
    }

    func testFinderMetadataIsExcludedButIndexesAndAppleDoubleAreVerified() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in [".DS_Store", "index.db", "._resource", ".localized"] { try Data(name.utf8).write(to: root.appendingPathComponent(name)) }
        let budget = MigrationWorkBudget.testing()
        let stats = try MigrationManifest.measure(root, budget: budget, progress: { _, _ in }, check: {})
        XCTAssertEqual(stats.ignoredMetadataCount, 1)
        XCTAssertEqual(stats.fileCount, 3)
        let manifest = try MigrationManifest.read(root)
        XCTAssertNil(try manifest.entry(".DS_Store"))
        XCTAssertNotNil(try manifest.entry("index.db"))
        XCTAssertNotNil(try manifest.entry("._resource"))
        try Data("changed by Finder".utf8).write(to: root.appendingPathComponent(".DS_Store"))
        try manifest.verify(root, budget: budget, progress: { _, _ in }, check: {})
        try Data("changed index".utf8).write(to: root.appendingPathComponent("index.db"))
        XCTAssertThrowsError(try manifest.verify(root, budget: budget, progress: { _, _ in }, check: {}))
    }

    func testManifestUsesDiskInsteadOfAggregateMemoryAndHonorsRowCaps() throws {
        var limits = MigrationResourceLimits.balanced
        XCTAssertEqual(limits.manifestBytes, 512 * 1024 * 1024)
        limits.memoryBytes = 1024 * 1024 * 1024
        XCTAssertEqual(limits.manifestBytes, 256 * 1024 * 1024)
        limits.memoryBytes = 4 * 1024 * 1024 * 1024
        XCTAssertEqual(limits.manifestBytes, 512 * 1024 * 1024)
        limits.manifestBytes = 16 * 1024
        XCTAssertEqual(limits.manifestBytes, 16 * 1024)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for index in 0..<100 { try Data().write(to: root.appendingPathComponent(String(repeating: "x", count: 120) + String(index))) }
        let sample = { MigrationResourceSample(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false) }
        XCTAssertEqual(try MigrationManifest.read(root, budget: MigrationWorkBudget(limits: limits, sample: sample)).fileCount, 100)
        limits.manifestBytes = 128 * 1024
        let budget = MigrationWorkBudget(limits: limits, sample: sample)
        let manifest = try MigrationManifest.read(root, budget: budget)
        XCTAssertEqual(manifest.fileCount, 100)
        try manifest.verify(root, budget: budget, progress: { _, _ in }, check: {})
        try Data("changed".utf8).write(to: root.appendingPathComponent(String(repeating: "x", count: 120) + "0"))
        XCTAssertThrowsError(try manifest.verify(root, budget: budget, progress: { _, _ in }, check: {}))
    }

    func testManifestMemoryBudgetAndSystemMetadataGuard() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for index in 0..<10 { try Data().write(to: root.appendingPathComponent(String(index))) }
        var limits = MigrationResourceLimits.conservative
        limits.manifestBytes = 256; limits.entriesPerSecond = 1e12
        let budget = MigrationWorkBudget(limits: limits, sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false) })
        XCTAssertThrowsError(try MigrationManifest.read(root, budget: budget))
        XCTAssertFalse(MigrationEngine.defaultSourceAllowed(MigrationCatalog.home.appendingPathComponent(".Spotlight-V100")))
        XCTAssertTrue(MigrationDiskFormat.isAllowed("APFS"))
        XCTAssertTrue(MigrationDiskFormat.isAllowed("hfs"))
        XCTAssertFalse(MigrationDiskFormat.isAllowed("exfat"))
    }

    func testVerificationCanReadThroughAnExplicitlyTrustedOriginalRootLink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appendingPathComponent("external")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try Data("data through original path".utf8).write(to: data.appendingPathComponent("file"))
        let original = root.appendingPathComponent("original")
        try FileManager.default.createSymbolicLink(at: original, withDestinationURL: data)
        let manifest = try MigrationManifest.read(data)
        try manifest.verify(original, budget: .testing(), followRootLink: true, progress: { _, _ in }, check: {})
        try Data("changed".utf8).write(to: data.appendingPathComponent("file"))
        XCTAssertThrowsError(try manifest.verify(original, budget: .testing(), followRootLink: true, progress: { _, _ in }, check: {}))
    }

    func testProgressIncludesCountsAndNeverFinishesBeforeCleanup() {
        let request = MigrationRequest(application: .init(name: "Test", bundleIdentifier: "example", path: ""), sourceParent: .init(path: "/source", bookmark: nil), directoryName: "data", targetRoot: .init(path: "/target", bookmark: nil))
        var record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "a", targetVolumeID: "b", createdAt: Date(), phase: .copying)
        var values: [MigrationRecord] = []
        let reporter = MigrationProgressReporter(record: record) { values.append($0) }
        reporter.begin(record, "正在复制运行数据", index: 5, count: 14, bytes: 100, files: 10)
        reporter.update(bytes: 50, files: 5)
        reporter.waiting(true)
        XCTAssertEqual(values.last?.workProgress?.completedBytes, 50)
        XCTAssertEqual(values.last?.workProgress?.completedFiles, 5)
        XCTAssertLessThan(values.last?.workProgress?.overallFraction ?? 1, 1)
        record.phase = .completed; record.originalRemoved = true
        reporter.finish(record)
        XCTAssertEqual(values.last?.workProgress?.overallFraction, 1)
        XCTAssertFalse(values.last?.workProgress?.waitingForResources ?? true)
    }
}

final class MigrationCacheCommandTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("cache-command-' fixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { if let root { try FileManager.default.removeItem(at: root) } }
    private func request(_ profile: MigrationProfile = .npmCache) throws -> MigrationRequest {
        let source = root.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        for child in ["_cacache", "_npx", "_prebuilds", "_logs"] {
            try FileManager.default.createDirectory(at: source.appendingPathComponent(child), withIntermediateDirectories: true)
            try Data("fixture".utf8).write(to: source.appendingPathComponent(child + "/keep"))
        }
        return .init(application: .init(name: "Fixture", bundleIdentifier: profile.bundleIdentifier!, path: ""), sourceParent: .init(path: root.path, bookmark: nil), directoryName: "cache", targetRoot: .init(path: root.path, bookmark: nil), profile: profile)
    }
    private var npm: MigrationCacheTools.Npm { .init(node: URL(fileURLWithPath: "/fixture/node"), cli: URL(fileURLWithPath: "/fixture/npm-cli.js")) }

    func testNpmUsesVendorCommandsAndOnlyFallsBackForPrebuilds() throws {
        let value = try request()
        var commands: [MigrationCacheCommand] = [], events: [MigrationCacheEvent] = []
        try MigrationCacheCleaner.clean(value, tools: .init(npm: npm), budget: .testing(), execute: { command in
            commands.append(command)
            return command.arguments.contains("--help") ? "npm cache clean; npm cache npx rm [<key>...]" : ""
        }, progress: { _, _ in }, event: { events.append($0) }, check: {})
        XCTAssertEqual(commands.count, 3)
        XCTAssertEqual(Array(commands[1].arguments.suffix(3)), ["cache", "clean", "--force"])
        XCTAssertEqual(Array(commands[2].arguments.suffix(4)), ["cache", "npx", "rm", "--force"])
        XCTAssertTrue(commands.allSatisfy(\.isolatesNpmConfig))
        XCTAssertTrue(commands.allSatisfy { $0.arguments.contains("--cache=" + value.source.path) && $0.arguments.contains("--offline") })
        XCTAssertNil(commands[0].environment["NODE_OPTIONS"])
        XCTAssertNil(commands[0].environment["NPM_TOKEN"])
        XCTAssertEqual(events.filter { $0.name == "delete.fallback" }.map(\.detail), [value.source.appendingPathComponent("_prebuilds").path])
        // Fake commands leave contents intact: successful commands must not be followed by manual deletion.
        XCTAssertTrue(FileManager.default.fileExists(atPath: value.source.appendingPathComponent("_cacache/keep").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: value.source.appendingPathComponent("_npx/keep").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: value.source.appendingPathComponent("_logs/keep").path))
    }

    func testOldNpmFallsBackOnlyForTargetsWithoutACommand() throws {
        let value = try request()
        var commands = 0
        try MigrationCacheCleaner.clean(value, tools: .init(npm: npm), budget: .testing(), execute: { _ in commands += 1; return "npm cache clean [<key>]" }, progress: { _, _ in }, event: { _ in }, check: {})
        XCTAssertEqual(commands, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: value.source.appendingPathComponent("_cacache/keep").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: value.source.appendingPathComponent("_npx").path))
    }

    func testFailedCleanupCommandNeverFallsBackToDeletion() throws {
        let value = try request()
        var events: [MigrationCacheEvent] = []
        XCTAssertThrowsError(try MigrationCacheCleaner.clean(value, tools: .init(npm: npm), budget: .testing(), execute: { command in
            if command.arguments.contains("--help") { return "npm cache clean; npm cache npx rm" }
            throw MigrationFailure("fixture command failed")
        }, progress: { _, _ in }, event: { events.append($0) }, check: {}))
        XCTAssertTrue(events.contains { $0.name == "command.failed" })
        XCTAssertFalse(events.contains { $0.name == "delete.fallback" })
        XCTAssertTrue(FileManager.default.fileExists(atPath: value.source.appendingPathComponent("_prebuilds/keep").path))
    }

    func testUnrecognizedSuccessfulHelpDoesNotPermitDeletionFallback() throws {
        let value = try request()
        var deleted = false
        XCTAssertThrowsError(try MigrationCacheCleaner.clean(value, tools: .init(npm: npm), budget: .testing(), execute: { _ in "unknown output" }, progress: { _, _ in }, event: { if $0.name == "delete.fallback" { deleted = true } }, check: {}))
        XCTAssertFalse(deleted)
    }

    func testFailedCapabilityProbeAlsoDoesNotFallBack() throws {
        let value = try request()
        var deleted = false
        XCTAssertThrowsError(try MigrationCacheCleaner.clean(value, tools: .init(npm: npm), budget: .testing(), execute: { _ in throw MigrationFailure("probe failure") }, progress: { _, _ in }, event: { if $0.name == "delete.fallback" { deleted = true } }, check: {}))
        XCTAssertFalse(deleted)
    }

    func testNvmUsesPinnedDirectoryAndArgumentsInsteadOfShellInterpolation() throws {
        let value = try request(.nvmCache)
        var command: MigrationCacheCommand?
        try MigrationCacheCleaner.clean(value, tools: .init(nvmScript: root.appendingPathComponent("nvm.sh")), budget: .testing(), execute: { command = $0; return "" }, progress: { _, _ in }, event: { _ in }, check: {})
        let selected = try XCTUnwrap(command)
        XCTAssertEqual(selected.executable.path, "/bin/bash")
        XCTAssertEqual(selected.environment["NVM_DIR"], root.path)
        XCTAssertTrue(selected.arguments.contains("--noprofile"))
        XCTAssertEqual(selected.arguments.last, value.source.path)
        XCTAssertFalse(selected.arguments[3].contains(root.path))
        XCTAssertNil(selected.environment["BASH_ENV"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: value.source.appendingPathComponent("_logs/keep").path))
    }

    func testMissingToolsUseOnlyAllowlistedDeletion() throws {
        let value = try request()
        try MigrationCacheCleaner.clean(value, tools: .init(), budget: .testing(), execute: { _ in XCTFail("No command should run"); return "" }, progress: { _, _ in }, event: { _ in }, check: {})
        XCTAssertFalse(FileManager.default.fileExists(atPath: value.source.appendingPathComponent("_cacache").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: value.source.appendingPathComponent("_logs/keep").path))
    }

    func testCommandRunnerCapturesOutputAndRejectsNonzeroExitWithoutLeakingOutput() throws {
        let good = MigrationCacheCommand(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "printf fixture-output"], environment: ["PATH": "/usr/bin:/bin"], title: "fixture")
        XCTAssertEqual(try MigrationArchiveTransfer.runCacheCommand(good, budget: .testing(), check: {}), "fixture-output")
        let bad = MigrationCacheCommand(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "printf private-fixture-output; exit 7"], environment: ["PATH": "/usr/bin:/bin"], title: "fixture")
        XCTAssertThrowsError(try MigrationArchiveTransfer.runCacheCommand(bad, budget: .testing(), check: {})) { error in
            XCTAssertTrue(error.localizedDescription.contains("7"))
            XCTAssertFalse(error.localizedDescription.contains("private-fixture-output"))
        }
    }
}

extension MigrationResourceTests {
    func testDiskManifestCursorDoesNotRestartAfterExhaustion() throws {
        let index = try MigrationManifestIndex(directory: nil, root: URL(fileURLWithPath: "/fixture"), links: false, full: true, recordID: nil)
        try index.append("one", .init(kind: "file", bytes: 1, permissions: 0o600, content: "hash", attributes: [:]), rowBudget: 1024)
        try index.finish()
        let reopened = try MigrationManifestIndex(reference: index.reference())
        let cursor = try reopened.cursor(kind: "file")
        XCTAssertEqual(try cursor.next()?.0, "one")
        for _ in 0..<10 { XCTAssertNil(try cursor.next()) }
        var replaced = try index.reference()
        replaced = .init(path: replaced.path, device: replaced.device, inode: replaced.inode + 1, info: replaced.info)
        XCTAssertThrowsError(try MigrationManifestIndex(reference: replaced))
    }

    func testLargeDiskManifestRemainsBoundedAndStreamsInParallel() throws {
        let before = try MigrationWorkBudget.systemSample().memoryBytes
        let index = try MigrationManifestIndex(directory: nil, root: URL(fileURLWithPath: "/fixture"), links: false, full: true, recordID: nil)
        let entry = MigrationManifest.Entry(kind: "file", bytes: 42, permissions: 0o600, content: String(repeating: "a", count: 64), attributes: ["owner": "501"])
        var peak = before
        // More rows than the failed Apple Developer migration, without creating user files.
        for batch in 0..<300 {
            try autoreleasepool {
                for item in 0..<2048 { try index.append("nested/file-\(batch * 2048 + item)", entry, rowBudget: 16 * 1024) }
            }
            if batch % 10 == 0 { peak = max(peak, try MigrationWorkBudget.systemSample().memoryBytes) }
        }
        try index.finish()
        XCTAssertEqual(index.info.count, 614_400)
        let reference = try index.reference()
        XCTAssertLessThan(try JSONEncoder().encode(reference).count, 4096)
        let reopened = try MigrationManifestIndex(reference: reference)
        let cursor = try reopened.cursor(kind: "file")
        let lock = NSLock()
        var counts = [Int](repeating: 0, count: 4)
        var errors: [String] = []
        DispatchQueue.concurrentPerform(iterations: 4) { worker in
            do {
                var count = 0
                while let _ = try cursor.next() { count += 1 }
                lock.lock(); counts[worker] = count; lock.unlock()
            } catch { lock.lock(); errors.append(error.localizedDescription); lock.unlock() }
        }
        peak = max(peak, try MigrationWorkBudget.systemSample().memoryBytes)
        XCTAssertTrue(errors.isEmpty, errors.joined(separator: "\n"))
        XCTAssertEqual(counts.reduce(0, +), 614_400)
        XCTAssertLessThan(peak - min(peak, before), 192 * 1024 * 1024)
        print("DISK_MANIFEST_STRESS rows=614400 footprintBefore=\(before) footprintPeak=\(peak) referenceBytes=\(try JSONEncoder().encode(reference).count)")
    }
}


extension MigrationResourceTests {
    func testManifestPermissionErrorsIdentifyPathAndOperationAndPreserveCancellation() {
        let path = URL(fileURLWithPath: "/fixture/Developer/restricted")
        XCTAssertThrowsError(try MigrationManifest.fileOperation(path, operation: "读取文件内容") { throw POSIXError(.EPERM) }) { error in
            XCTAssertTrue(error.localizedDescription.contains(path.path))
            XCTAssertTrue(error.localizedDescription.contains("读取文件内容") || error.localizedDescription.contains("read file contents"))
        }
        XCTAssertThrowsError(try MigrationManifest.fileOperation(path, operation: "读取文件内容") { throw CancellationError() }) { error in XCTAssertTrue(error is CancellationError) }
    }
}

extension MigrationResourceTests {
    func testSessionLockWaitDoesNotBankIOCreditOrChargeIdleCPU() throws {
        var clock = 0.0
        var limits = MigrationResourceLimits.balanced; limits.bytesPerSecond = 1024 * 1024
        var waiting: [Bool] = []
        let budget = MigrationWorkBudget(limits: limits,
            sample: { .init(cpuSeconds: clock * 3, memoryBytes: 0, underPressure: false, critical: false) },
            now: { clock }, sleep: { duration in clock = clock < 2 ? min(2, clock + duration) : clock + duration },
            sessionLocked: { clock < 2 })
        budget.waiting = { waiting.append($0) }
        try budget.check(bytes: 1024 * 1024)
        XCTAssertEqual(clock, 3, accuracy: 0.001)
        XCTAssertEqual(waiting.first, true)
        XCTAssertEqual(waiting.last, false)
    }

    func testSessionLockWaitRemainsCancelable() {
        var checks = 0
        let budget = MigrationWorkBudget(sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false) },
            sleep: { _ in }, cancel: { checks += 1; if checks >= 3 { throw CancellationError() } }, sessionLocked: { true })
        var waiting: [Bool] = []; budget.waiting = { waiting.append($0) }
        XCTAssertThrowsError(try budget.check()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(waiting, [true, false])
    }

    func testMemoryProtectionStillStopsWorkDuringSessionLock() {
        let budget = MigrationWorkBudget(sample: { .init(cpuSeconds: 0, memoryBytes: UInt64.max, underPressure: false, critical: false) }, sleep: { _ in }, sessionLocked: { true })
        XCTAssertThrowsError(try budget.check()) { XCTAssertTrue($0.localizedDescription.contains("内存")) }
    }

    func testPermissionSyscallRacingLockRetriesButUnlockedDenialDoesNot() throws {
        var locked = false, clock = 0.0, attempts = 0
        let budget = MigrationWorkBudget(sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false) }, now: { clock }, sleep: { clock += $0; locked = false }, sessionLocked: { locked })
        let value: Int = try budget.performIO {
            attempts += 1
            if attempts == 1 { locked = true; errno = EPERM; return -1 }
            return 42
        }
        XCTAssertEqual(value, 42); XCTAssertEqual(attempts, 2)
        attempts = 0
        let denied: Int = try budget.performIO { attempts += 1; errno = EACCES; return -1 }
        XCTAssertEqual(denied, -1); XCTAssertEqual(attempts, 1); XCTAssertEqual(errno, EACCES)
    }

    func testMetadataPermissionRaceRetriesOnlyAfterUnlockAndKeepsErrorContext() throws {
        var locked = false, clock = 0.0, attempts = 0
        let budget = MigrationWorkBudget(sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false) }, now: { clock }, sleep: { clock += $0; locked = false }, sessionLocked: { locked })
        let path = URL(fileURLWithPath: "/fixture/Developer/metadata")
        let value: Int = try MigrationManifest.fileOperation(path, operation: "读取文件内容", budget: budget) {
            attempts += 1
            if attempts == 1 { locked = true; throw CocoaError(.fileReadNoPermission) }
            return 42
        }
        XCTAssertEqual(value, 42); XCTAssertEqual(attempts, 2)
        attempts = 0
        XCTAssertThrowsError(try MigrationManifest.fileOperation(path, operation: "读取文件内容", budget: budget) {
            attempts += 1; throw POSIXError(.EACCES)
        }) { XCTAssertTrue($0.localizedDescription.contains(path.path)) }
        XCTAssertEqual(attempts, 1)
    }

    func testCopyPausedForSessionLockKeepsBytesAndDigestExact() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("lock-copy-" + UUID().uuidString)
        let source = root.appendingPathComponent("source"), target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data(repeating: 73, count: 3 * 1024 * 1024 + 17)
        try payload.write(to: source.appendingPathComponent("payload"))
        let baseline = try MigrationManifest.read(source)
        var clock = 0.0, probes = 0, locked = false, didLock = false
        var limits = MigrationResourceLimits.balanced; limits.bytesPerSecond = 1e15; limits.entriesPerSecond = 1e12; limits.copyWorkers = 1
        let budget = MigrationWorkBudget(limits: limits,
            sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false) },
            now: { clock += 0.01; return clock }, sleep: { clock += $0; locked = false },
            sessionLocked: { probes += 1; if probes == 5 { locked = true; didLock = true }; return locked })
        var bytes: Int64 = 0
        try MigrationFileCopier.copy(source, to: target, manifest: baseline, budget: budget, progress: { bytes = $0; _ = $1 }, check: {})
        XCTAssertTrue(didLock)
        XCTAssertEqual(bytes, Int64(payload.count))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("payload")), payload)
        try baseline.verify(target, budget: .testing(), progress: { _, _ in }, check: {})
    }
}

extension MigrationResourceTests {
    func testOriginalCleanupHandlesFinderMetadataCreatedImmediatelyBeforeRmdir() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-finder-race-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("verified source".utf8).write(to: root.appendingPathComponent("payload"))
        var injected = false
        try MigrationFileCopier.removeOriginal(root, budget: .testing(), removeDirectory: { path in
            if path == root.path && !injected {
                injected = true
                try! Data("Finder cache".utf8).write(to: root.appendingPathComponent(".DS_Store"))
            }
            return Darwin.rmdir(path)
        }, progress: { _, _ in })
        XCTAssertTrue(injected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
}

extension MigrationResourceTests {
    func testCleanupPreservesNewApplicationDataInsteadOfRetryDeletingIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-new-data-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let newData = root.appendingPathComponent("application.db")
        var attempts = 0
        XCTAssertThrowsError(try MigrationFileCopier.removeOriginal(root, budget: .testing(), removeDirectory: { path in
            attempts += 1
            try! Data("new application data".utf8).write(to: newData)
            return Darwin.rmdir(path)
        }, progress: { _, _ in })) { error in
            XCTAssertTrue(error.localizedDescription.contains(root.path))
            XCTAssertTrue(error.localizedDescription.contains("application.db"))
        }
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(try Data(contentsOf: newData), Data("new application data".utf8))
    }

    func testCleanupDoesNotFollowRegeneratedFinderNamedSymlink() throws {
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-link-race-" + UUID().uuidString)
        let root = fixture.appendingPathComponent("original"), outside = fixture.appendingPathComponent("keep")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        try Data("outside source".utf8).write(to: outside)
        XCTAssertThrowsError(try MigrationFileCopier.removeOriginal(root, budget: .testing(), removeDirectory: { path in
            try! FileManager.default.createSymbolicLink(at: root.appendingPathComponent(".DS_Store"), withDestinationURL: outside)
            return Darwin.rmdir(path)
        }, progress: { _, _ in }))
        XCTAssertEqual(try Data(contentsOf: outside), Data("outside source".utf8))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent(".DS_Store").path), outside.path)
    }

    func testCleanupBoundsRepeatedFinderMetadataRegeneration() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-continuous-finder-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var attempts = 0
        XCTAssertThrowsError(try MigrationFileCopier.removeOriginal(root, budget: .testing(), removeDirectory: { path in
            attempts += 1
            try! Data("regenerated".utf8).write(to: root.appendingPathComponent(".DS_Store"))
            return Darwin.rmdir(path)
        }, progress: { _, _ in })) { error in
            XCTAssertTrue(error.localizedDescription.contains(root.path))
            XCTAssertTrue(error.localizedDescription.contains(".DS_Store"))
        }
        XCTAssertLessThanOrEqual(attempts, 4)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path))
    }
}

extension MigrationResourceTests {
    func testCleanupRetriesWhenWriterRemovesItsMetadataBeforeInspection() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-vanished-finder-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var injected = false, writerRemoved = false
        let metadata = root.appendingPathComponent(".DS_Store")
        let budget = MigrationWorkBudget.testing(cancel: {
            if injected && !writerRemoved {
                try FileManager.default.removeItem(at: metadata)
                writerRemoved = true
            }
        })
        try MigrationFileCopier.removeOriginal(root, budget: budget, removeDirectory: { path in
            if !injected { try! Data("temporary Finder metadata".utf8).write(to: metadata); injected = true }
            return Darwin.rmdir(path)
        }, progress: { _, _ in })
        XCTAssertTrue(writerRemoved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
}
