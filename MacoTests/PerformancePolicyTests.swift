import Darwin
import Foundation
import XCTest
@testable import Maco

final class PerformancePolicyTests: XCTestCase {
    private func report(speed: Double = 800, metadata: Double = 2_000, memory: UInt64 = 8 * 1024 * 1024 * 1024,
                        parallel: Double = 3000, date: Date = Date()) -> SystemPerformanceReport {
        let disk = DiskPerformanceSample(volumeID: "source", readBytesPerSecond: speed * 1024 * 1024,
            writeBytesPerSecond: speed * 1024 * 1024, synchronizedFilesPerSecond: metadata)
        return .init(measuredAt: date, hardware: SystemPerformanceReport.hardwareIdentity, processorCount: 8,
            physicalMemory: 24 * 1024 * 1024 * 1024, availableMemory: memory,
            singleCoreHashBytesPerSecond: 1000 * 1024 * 1024, parallelHashBytesPerSecond: parallel * 1024 * 1024,
            testedWorkers: 4, memoryCopyBytesPerSecond: 8000 * 1024 * 1024, source: disk,
            target: .init(volumeID: "target", readBytesPerSecond: disk.readBytesPerSecond,
                          writeBytesPerSecond: disk.writeBytesPerSecond, synchronizedFilesPerSecond: metadata))
    }
    func testFastDiskScalableCPUAndMemoryEnableBoundedConcurrency() {
        let value = MigrationPerformancePlanner.recommend(report(), bytes: 16 * 1024 * 1024 * 1024, files: 100_000)
        XCTAssertEqual(value.policy.copyWorkers, 4)
        XCTAssertEqual(value.policy.archiveThreads, 4)
        XCTAssertEqual(value.archiveVolume, .gib1)
        XCTAssertEqual(value.policy.ioBytesPerSecond, 800 * 1024 * 1024 * 0.85, accuracy: 1)
        XCTAssertLessThanOrEqual(value.policy.memoryBytes, 4 * 1024 * 1024 * 1024)
    }
    func testSlowDiskOrMetadataAndLimitedMemoryAvoidIOContention() {
        for sample in [report(speed: 90), report(metadata: 30), report(memory: 1024 * 1024 * 1024)] {
            let value = MigrationPerformancePlanner.recommend(sample, bytes: 10_000, files: 30_000)
            XCTAssertEqual(value.policy.copyWorkers, 1)
            if sample.availableMemory < 2 * 1024 * 1024 * 1024 { XCTAssertEqual(value.policy.archiveThreads, 1) }
        }
        XCTAssertEqual(MigrationPerformancePlanner.recommend(report(speed: 90), bytes: 1, files: 1).archiveVolume, .mib256)
        XCTAssertEqual(MigrationPerformancePlanner.recommend(report(parallel: 1100), bytes: 1, files: 1).policy.copyWorkers, 1)
        XCTAssertEqual(MigrationPerformancePlanner.recommend(report(), bytes: 1, files: 1, availableMemory: 512 * 1024 * 1024).policy.copyWorkers, 1)
    }
    func testDecodedPolicyCannotRequestUnboundedWorkersMemoryOrNonfiniteRates() throws {
        var policy = MigrationPerformancePlanner.recommend(report(), bytes: 1, files: 1).policy
        policy.archiveThreads = Int.max; policy.copyWorkers = Int.max
        policy.cpuCores = .infinity; policy.memoryBytes = .max; policy.ioBytesPerSecond = .nan
        XCTAssertLessThanOrEqual(policy.limits.copyWorkers, 4)
        XCTAssertLessThanOrEqual(policy.limits.archiveThreads, 4)
        XCTAssertEqual(policy.limits.cpuFraction, 1)
        XCTAssertLessThanOrEqual(policy.limits.memoryBytes, 4 * 1024 * 1024 * 1024)
        XCTAssertTrue(policy.limits.bytesPerSecond.isFinite)
    }
    func testCacheRequiresVolumePairFreshnessAndValidRates() throws {
        let suite = "performance-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        let cache = SystemPerformanceCache(defaults: defaults)
        cache.save(report())
        XCTAssertNotNil(cache.load(source: "source", target: "target"))
        XCTAssertNil(cache.load(source: "source", target: "another-disk"))
        cache.save(report(date: Date().addingTimeInterval(-1801)))
        XCTAssertNil(cache.load(source: "source", target: "target"))
        XCTAssertFalse(report(speed: 0).reusable(sourceID: "source", targetID: "target"))
        XCTAssertFalse(report(date: Date().addingTimeInterval(100)).reusable(sourceID: "source", targetID: "target"))
    }
    func testPolicySurvivesJournalRoundTripAndOldRequestsRemainReadable() throws {
        let request = MigrationRequest(application: .init(name: "Fixture", bundleIdentifier: "test", path: ""),
            sourceParent: .init(path: "/source", bookmark: nil), directoryName: "data", targetRoot: .init(path: "/target", bookmark: nil))
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        XCTAssertNil(try decoder.decode(MigrationRequest.self, from: encoder.encode(request)).performancePolicy)
        let policy = MigrationPerformancePlanner.recommend(report(), bytes: 1, files: 1).policy
        let record = MigrationRecord(id: UUID(), request: request.withPerformancePolicy(policy), sourceVolumeID: "source", targetVolumeID: "target", createdAt: Date(), phase: .copying)
        XCTAssertEqual(try decoder.decode(MigrationRecord.self, from: encoder.encode(record)).request.performancePolicy, policy)
    }
    func testBoundedProbeCreatesAndRemovesOnlyItsOwnFilesAndCancellationCleansUp() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("performance-fixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sentinel = root.appendingPathComponent("valuable-data")
        try Data("keep".utf8).write(to: sentinel)
        let config = SystemPerformanceProbe.Configuration(diskBytes: 1024 * 1024, sampleSeconds: 0.01, metadataFiles: 2)
        let value = try SystemPerformanceProbe.run(sourceDirectory: root, targetDirectory: root, sourceID: "source", targetID: "target", configuration: config, pressureCheck: {})
        XCTAssertTrue(value.reusable(sourceID: "source", targetID: "target"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["valuable-data"])
        var targetStarted = false
        XCTAssertThrowsError(try SystemPerformanceProbe.run(sourceDirectory: root, targetDirectory: root, sourceID: "source", targetID: "target", configuration: config,
            check: { if targetStarted { throw CancellationError() } }, pressureCheck: {}, progress: { if $0 == "正在测试目标磁盘性能" { targetStarted = true } }))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["valuable-data"])
        XCTAssertEqual(try Data(contentsOf: sentinel), Data("keep".utf8))
    }
    private func parallelBudget(_ control: MigrationCancellation = .init()) -> MigrationWorkBudget {
        var limits = MigrationResourceLimits.balanced
        limits.copyWorkers = 4; limits.bytesPerSecond = 1e12; limits.entriesPerSecond = 1e9
        let budget = MigrationWorkBudget(limits: limits,
            sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false) }, cancel: control.check)
        budget.control = control; return budget
    }
    func testParallelCopyPreservesMetadataLinksAndResumesPartialFiles() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("parallel-copy-" + UUID().uuidString)
        let source = root.appendingPathComponent("source"), target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("nested"), withIntermediateDirectories: true)
        defer { _ = chmod(target.appendingPathComponent("nested").path, 0o700); try? FileManager.default.removeItem(at: root) }
        for index in 0..<12 {
            try Data(repeating: UInt8(index), count: 128 * 1024).write(to: source.appendingPathComponent("nested/file-\(index)"))
        }
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("link").path, withDestinationPath: "nested/file-0")
        XCTAssertEqual(chmod(source.appendingPathComponent("nested").path, 0o500), 0)
        let manifest = try MigrationManifest.read(source)
        try FileManager.default.createDirectory(at: target.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data(repeating: 4, count: 1000).write(to: target.appendingPathComponent("nested/file-4"))
        var lastBytes: Int64 = 0, lastFiles = 0
        try MigrationFileCopier.copy(source, to: target, manifest: manifest, budget: parallelBudget(), resume: true, progress: { bytes, files in
            XCTAssertGreaterThanOrEqual(bytes, lastBytes); XCTAssertGreaterThanOrEqual(files, lastFiles)
            lastBytes = bytes; lastFiles = files
        }, check: {})
        try manifest.verify(target, budget: .testing(), progress: { _, _ in }, check: {})
        XCTAssertEqual(lastBytes, manifest.bytes)
        XCTAssertEqual(lastFiles, manifest.fileCount)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: target.appendingPathComponent("link").path), "nested/file-0")
    }
    func testParallelCopyCancellationJoinsWorkersAndRejectsCorruptResume() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("parallel-cancel-" + UUID().uuidString)
        let source = root.appendingPathComponent("source"), target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<8 { try Data(repeating: 7, count: 2 * 1024 * 1024).write(to: source.appendingPathComponent("file-\(index)")) }
        let manifest = try MigrationManifest.read(source)
        let control = MigrationCancellation()
        XCTAssertThrowsError(try MigrationFileCopier.copy(source, to: target, manifest: manifest, budget: parallelBudget(control), progress: { bytes, _ in
            if bytes > 0 { control.cancel() }
        }, check: control.check))
        let interrupted = try FileManager.default.contentsOfDirectory(atPath: target.path)
        XCTAssertLessThan(interrupted.count, 8)
        try FileManager.default.removeItem(at: target)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data([0]).write(to: target.appendingPathComponent("file-0"))
        XCTAssertThrowsError(try MigrationFileCopier.copy(source, to: target, manifest: manifest, budget: parallelBudget(), resume: true, progress: { _, _ in }, check: {}))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("file-0")), Data([0]))
        try manifest.verify(source, budget: .testing(), progress: { _, _ in }, check: {})
    }
    func testConcurrentWorkersShareOneAggregateIOBudget() throws {
        var time = 0.0
        var limits = MigrationResourceLimits.balanced
        limits.copyWorkers = 4; limits.bytesPerSecond = 1024 * 1024
        let budget = MigrationWorkBudget(limits: limits,
            sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false) },
            now: { time }, sleep: { time += $0 })
        let lock = NSLock(); var failure: Error?
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            do { for _ in 0..<4 { try budget.check(bytes: 1024 * 1024) } }
            catch { lock.lock(); failure = error; lock.unlock() }
        }
        XCTAssertNil(failure)
        XCTAssertEqual(time, 16, accuracy: 0.01, "Four workers must not multiply the shared I/O allowance")
    }

    func testParallelArchiveBudgetPreservesSidecarsAndMetadata() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("parallel-archive-" + UUID().uuidString)
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(repeating: 0x35, count: 2 * 1024 * 1024).write(to: source.appendingPathComponent("payload"))
        try Data("physical sidecar".utf8).write(to: source.appendingPathComponent("._payload"))
        let request = MigrationRequest(application: .init(name: "Test", bundleIdentifier: "fixture", path: ""),
            sourceParent: .init(path: root.path, bookmark: nil), directoryName: "source", targetRoot: .init(path: root.path, bookmark: nil), transferMethod: .sevenZip)
        let record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "s", targetVolumeID: "t", createdAt: Date(), phase: .backingUp)
        try FileManager.default.createDirectory(at: record.transaction, withIntermediateDirectories: true)
        let manifest = try MigrationManifest.read(source)
        var limits = MigrationResourceLimits.balanced
        limits.archiveThreads = 4; limits.cpuFraction = 4.5; limits.bytesPerSecond = 1e12; limits.entriesPerSecond = 1e9
        let budget = MigrationWorkBudget(limits: limits, sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false) })
        _ = try MigrationArchiveTransfer.pack(source, record: record, manifest: manifest, budget: budget, progress: { _, _ in }, check: {})
        try MigrationArchiveTransfer.extract(record, to: record.backup, budget: budget, progress: { _, _ in }, check: {})
        try manifest.verify(record.backup, budget: .testing(), progress: { _, _ in }, check: {})
        XCTAssertEqual(try Data(contentsOf: record.backup.appendingPathComponent("._payload")), Data("physical sidecar".utf8))
    }

}

extension PerformancePolicyTests {
    func testClonedRuntimeTreePreservesBackupWhenRuntimeChangesAndResumesSafely() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("clone-copy-" + UUID().uuidString)
        let source = root.appendingPathComponent("backup"), target = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = source.appendingPathComponent("sample")
        let payload = Data(repeating: 42, count: 2 * 1024 * 1024)
        try payload.write(to: file)
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("link").path, withDestinationPath: "sample")
        let manifest = try MigrationManifest.read(source)
        var copied: Int64 = 0
        var activities: [MigrationTransferActivity] = []
        try MigrationFileCopier.copy(source, to: target, manifest: manifest, budget: parallelBudget(), preferClones: true,
            activity: { activities.append($0) }, progress: { bytes, _ in copied = bytes }, check: {})
        XCTAssertEqual(activities.first?.operation, .transferringFile)
        XCTAssertEqual(activities.first?.name, "sample")
        XCTAssertEqual(activities.last?.finished, true)
        XCTAssertEqual(copied, Int64(payload.count))
        try manifest.verify(target, budget: parallelBudget(), progress: { _, _ in }, check: {})
        var left = stat(), right = stat()
        XCTAssertEqual(lstat(file.path, &left), 0)
        XCTAssertEqual(lstat(target.appendingPathComponent("sample").path, &right), 0)
        XCTAssertNotEqual(left.st_ino, right.st_ino, "A hard link is not an independent recovery copy")
        // Resume must validate existing clones too, instead of treating them as completed blindly.
        try MigrationFileCopier.copy(source, to: target, manifest: manifest, budget: parallelBudget(), resume: true, preferClones: true,
            progress: { _, _ in }, check: {})
        let handle = try FileHandle(forWritingTo: target.appendingPathComponent("sample"))
        try handle.write(contentsOf: Data([99])); try handle.close()
        XCTAssertEqual(try Data(contentsOf: file), payload)
        XCTAssertThrowsError(try MigrationFileCopier.copy(source, to: target, manifest: manifest, budget: parallelBudget(), resume: true, preferClones: true,
            progress: { _, _ in }, check: {}))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("sample")).first, 99)
    }

    func testCloneDoesNotOverwriteExistingFileAndPreservesReadOnlyMetadata() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("clone-metadata-" + UUID().uuidString)
        let source = root.appendingPathComponent("backup"), target = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = source.appendingPathComponent("read-only")
        try Data("original".utf8).write(to: file)
        let attribute = Data("metadata".utf8)
        XCTAssertEqual(attribute.withUnsafeBytes { setxattr(file.path, "com.maco.test", $0.baseAddress, attribute.count, 0, 0) }, 0)
        XCTAssertEqual(chmod(file.path, 0o400), 0)
        let manifest = try MigrationManifest.read(source)
        try MigrationFileCopier.copy(source, to: target, manifest: manifest, budget: parallelBudget(), preferClones: true,
            progress: { _, _ in }, check: {})
        try manifest.verify(target, budget: parallelBudget(), progress: { _, _ in }, check: {})
        XCTAssertThrowsError(try MigrationFileCopier.copy(source, to: target, manifest: manifest, budget: parallelBudget(), preferClones: true,
            progress: { _, _ in }, check: {}))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("read-only")), Data("original".utf8))
    }
}

extension PerformancePolicyTests {
    func testCopyAndClonePreserveSymbolicLinkAttributesWithoutTouchingTargets() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("link-xattrs-" + UUID().uuidString)
        let source=root.appendingPathComponent("source"), backup=root.appendingPathComponent("backup"), data=root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let outside=root.appendingPathComponent("outside")
        try Data("target must not change".utf8).write(to: outside)
        try Data("inside".utf8).write(to: source.appendingPathComponent("file"))
        let name="com.apple.assetsd.thumbnailCameraPreviewImageAssetID"
        let sentinel=Data("outside sentinel".utf8)
        XCTAssertEqual(sentinel.withUnsafeBytes { setxattr(outside.path,name,$0.baseAddress,sentinel.count,0,0) },0)
        for (link,target) in [("absolute",outside.path),("relative","file"),("dangling",root.appendingPathComponent("missing").path)] {
            let path=source.appendingPathComponent(link)
            try FileManager.default.createSymbolicLink(atPath:path.path,withDestinationPath:target)
            let attribute=Data(("asset-"+link).utf8)
            XCTAssertEqual(attribute.withUnsafeBytes { setxattr(path.path,name,$0.baseAddress,attribute.count,0,XATTR_NOFOLLOW) },0)
        }
        let baseline=try MigrationManifest.read(source,preserveSymbolicLinks:true)
        try MigrationFileCopier.copy(source,to:backup,manifest:baseline,budget:parallelBudget(),progress:{_,_ in},check:{})
        try baseline.verify(backup,budget:parallelBudget(),progress:{_,_ in},check:{})
        // Restart must repair attributes on already-created links, including broken/absolute links.
        let damaged=backup.appendingPathComponent("absolute"), wrong=Data("damaged".utf8)
        XCTAssertEqual(wrong.withUnsafeBytes { setxattr(damaged.path,name,$0.baseAddress,wrong.count,0,XATTR_NOFOLLOW) },0)
        try MigrationFileCopier.copy(source,to:backup,manifest:baseline,budget:parallelBudget(),resume:true,progress:{_,_ in},check:{})
        try baseline.verify(backup,budget:parallelBudget(),progress:{_,_ in},check:{})
        try MigrationFileCopier.copy(backup,to:data,manifest:baseline,budget:parallelBudget(),preferClones:true,progress:{_,_ in},check:{})
        try baseline.verify(data,budget:parallelBudget(),progress:{_,_ in},check:{})
        var received=Data(count:sentinel.count)
        let length=received.withUnsafeMutableBytes { getxattr(outside.path,name,$0.baseAddress,sentinel.count,0,0) }
        XCTAssertEqual(length,sentinel.count);XCTAssertEqual(received,sentinel)
        XCTAssertEqual(try Data(contentsOf:outside),Data("target must not change".utf8))
    }
}
