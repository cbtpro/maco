import Foundation
import XCTest
@testable import Maco

final class BackgroundTaskTests: XCTestCase {
    func testAIUsageTasksPersistProviderAndRemainEligibleAfterRestart() throws {
        let now = Date()
        let jobs = [ScheduledBackgroundTask.Kind.chatGPTUsage, .openAIAPIBalance, .deepSeekBalance].map {
            ScheduledBackgroundTask(name: $0.rawValue, kind: $0, interval: 300, enabled: true)
        }
        XCTAssertEqual(jobs.compactMap(\.aiUsageKind), [.subscription, .openAIAPI, .deepSeek])
        var state = BackgroundScheduleState(); try state.replaceJobs(jobs, now: now)
        state = try JSONDecoder().decode(BackgroundScheduleState.self, from: JSONEncoder().encode(state))
        let due = now.addingTimeInterval(301)
        let first = state.claimDue(at: due, excluding: [], limit: 2)
        XCTAssertEqual(first.count, 2)
        XCTAssertEqual(state.claimDue(at: due, excluding: Set(first.map(\.id)), limit: 1).count, 1)
        var result = BackgroundTaskResult(taskID: jobs[0].id, trigger: .scheduled, started: now, finished: now, workerPID: 7)
        result.aiUsageKind = .subscription; result.aiUsageUpdatedAt = now
        XCTAssertEqual(try JSONDecoder().decode(BackgroundTaskResult.self, from: JSONEncoder().encode(result)), result)
    }
    func testAIUsageHelperIsEmbeddedInUIAndLoginAgentWithStableSharedIdentity() throws {
        let agent = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchAgents/MacoBackgroundAgent.app")
        let relative = "Contents/XPCServices/MacoAIUsageHelper.xpc"
        let ui = try XCTUnwrap(Bundle(url: Bundle.main.bundleURL.appendingPathComponent(relative)))
        let worker = try XCTUnwrap(Bundle(url: agent.appendingPathComponent(relative)))
        XCTAssertEqual(ui.bundleIdentifier, worker.bundleIdentifier)
        XCTAssertEqual(ui.bundleIdentifier, Bundle.main.bundleIdentifier! + ".background-agent.ai-usage-helper")
        XCTAssertEqual(ui.object(forInfoDictionaryKey: "MacoBackgroundGroupIdentifier") as? String,
                       Bundle.main.object(forInfoDictionaryKey: "MacoBackgroundGroupIdentifier") as? String)
        XCTAssertNotNil(worker.executableURL)
    }

    func testDisabledTaskHasNoAutomaticRunAndTriggerSurvivesPersistence() throws {
        let now = Date()
        let job = ScheduledBackgroundTask(name: "Disk", kind: .diskSpace, interval: 60)
        var state = BackgroundScheduleState()
        try state.replaceJobs([job], now: now)
        XCTAssertFalse(job.enabled)
        XCTAssertNil(state.nextRuns[job.id.uuidString])
        XCTAssertTrue(state.claimDue(at: now.addingTimeInterval(86400), excluding: [], limit: 2).isEmpty)
        let result = BackgroundTaskResult(taskID: job.id, trigger: .manual, started: now, finished: now, workerPID: 123)
        XCTAssertEqual(try JSONDecoder().decode(BackgroundTaskResult.self, from: JSONEncoder().encode(result)).trigger, .manual)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
        old.removeValue(forKey: "trigger")
        XCTAssertNil(try JSONDecoder().decode(BackgroundTaskResult.self, from: JSONSerialization.data(withJSONObject: old)).trigger)
    }
    func testSchedulerPersistsCadenceAndOnlyClaimsMissedJobsOnce() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let job = ScheduledBackgroundTask(name: "Disk", kind: .diskSpace, interval: 60, enabled: true)
        var state = BackgroundScheduleState()
        try state.replaceJobs([job], now: now)
        XCTAssertTrue(state.claimDue(at: now, excluding: [], limit: 2).isEmpty)
        let later = now.addingTimeInterval(86400)
        let encoded = try JSONEncoder().encode(state)
        state = try JSONDecoder().decode(BackgroundScheduleState.self, from: encoded)
        XCTAssertEqual(state.claimDue(at: later, excluding: [], limit: 2).map(\.id), [job.id])
        XCTAssertTrue(state.claimDue(at: later, excluding: [], limit: 2).isEmpty)
        XCTAssertEqual(state.nextRuns[job.id.uuidString], later.addingTimeInterval(60))
    }
    func testSchedulerRespectsConcurrencyDisableRemovalAndConfigurationChanges() throws {
        let now = Date(timeIntervalSince1970: 1000)
        var jobs = (0..<3).map { ScheduledBackgroundTask(name: "Task \($0)", kind: .systemSnapshot, interval: 60, enabled: true) }
        var state = BackgroundScheduleState(); try state.replaceJobs(jobs, now: now)
        let due = now.addingTimeInterval(70)
        let first = state.claimDue(at: due, excluding: [], limit: 2)
        XCTAssertEqual(first.count, 2)
        XCTAssertTrue(state.claimDue(at: due, excluding: [], limit: 0).isEmpty)
        XCTAssertTrue(state.claimDue(at: due, excluding: Set(jobs.map(\.id)), limit: 2).isEmpty)
        jobs[0].enabled = false; jobs[1].interval = 120; jobs.removeLast()
        try state.replaceJobs(jobs, now: due)
        XCTAssertEqual(state.nextRuns.count, 1)
        XCTAssertEqual(state.nextRuns[jobs[1].id.uuidString], due.addingTimeInterval(120))
    }
    func testRejectsInvalidSchedulesAndNetworkRequests() {
        for interval in [0.0, 59, 86401, .nan, .infinity] {
            XCTAssertThrowsError(try ScheduledBackgroundTask(name: "bad", kind: .diskSpace, interval: interval).validate())
        }
        XCTAssertThrowsError(try ScheduledBackgroundTask(name: " ", kind: .diskSpace, interval: 60).validate())
        XCTAssertThrowsError(try ScheduledBackgroundTask(name: "network", kind: .networkProbe, interval: 60).validate())
        for address in ["", "-c 10", "example.com\r\nInjected: header", String(repeating: "x", count: 2049)] {
            XCTAssertThrowsError(try BackgroundNetworkRequest(kind: .http, address: address).validate())
        }
        let job = ScheduledBackgroundTask(name: "one", kind: .diskSpace, interval: 60)
        var state = BackgroundScheduleState()
        XCTAssertThrowsError(try state.replaceJobs([job, job], now: Date()))
        XCTAssertThrowsError(try state.replaceJobs((0..<33).map { ScheduledBackgroundTask(name: "\($0)", kind: .diskSpace, interval: 60) }, now: Date()))
    }
    func testStoreRestartsAndPreservesCorruptInput() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = BackgroundScheduleStore(directory: root)
        var state = BackgroundScheduleState(); try state.replaceJobs([.init(name: "Disk", kind: .diskSpace, interval: 60, enabled: true)], now: Date())
        try store.save(state)
        XCTAssertEqual(try store.load(), state)
        let corrupt = Data("broken json".utf8); try corrupt.write(to: store.file)
        XCTAssertThrowsError(try store.load())
        XCTAssertEqual(try Data(contentsOf: store.file), corrupt)
        let attributes = try FileManager.default.attributesOfItem(atPath: store.file.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }
    func testStoreRejectsSymlinkAndOversizedData() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = BackgroundScheduleStore(directory: root.appendingPathComponent("jobs"))
        try store.save(.init())
        let other = root.appendingPathComponent("other"); try Data("keep".utf8).write(to: other)
        try FileManager.default.removeItem(at: store.file)
        try FileManager.default.createSymbolicLink(at: store.file, withDestinationURL: other)
        XCTAssertThrowsError(try store.load()); XCTAssertThrowsError(try store.save(.init()))
        XCTAssertEqual(try Data(contentsOf: other), Data("keep".utf8))
        try FileManager.default.removeItem(at: store.file)
        try Data(repeating: 0, count: 256 * 1024 + 1).write(to: store.file)
        XCTAssertThrowsError(try store.load())
    }
    func testHistoryIsBoundedAndCPUUsesTickDeltasIncludingCounterWrap() {
        var state = BackgroundScheduleState()
        for _ in 0..<105 { state.finish(.init(taskID: UUID(), started: Date(), finished: Date(), workerPID: 1)) }
        XCTAssertEqual(state.results.count, 100)
        var old = fixture([100, 50, 800, 50]); var new = fixture([120, 60, 850, 70])
        XCTAssertEqual(new.cpuUsage(since: old), 0.5)
        XCTAssertNil(new.cpuUsage(since: nil)); XCTAssertNil(old.cpuUsage(since: old))
        old.cpuTicks = [UInt32.max - 4, 0, 100, 0]; new.cpuTicks = [10, 0, 115, 0]
        XCTAssertEqual(new.cpuUsage(since: old), 0.5)
    }
    func testSystemSnapshotAndScheduledHistoryPreserveAllVolumesAndDecodeLegacySnapshots() throws {
        var snapshot = fixture([1, 1, 8, 0])
        let legacy = try JSONEncoder().encode(snapshot)
        XCTAssertNil(try JSONDecoder().decode(BackgroundSystemSnapshot.self, from: legacy).storageVolumes)
        snapshot.storageVolumes = monitoringVolumes()
        XCTAssertEqual(try JSONDecoder().decode(BackgroundSystemSnapshot.self, from: JSONEncoder().encode(snapshot)), snapshot)
        let result = BackgroundTaskResult(taskID: UUID(), started: Date(), finished: Date(), workerPID: 7, snapshot: snapshot)
        var history = BackgroundScheduleState(); history.finish(result)
        XCTAssertEqual(try JSONDecoder().decode(BackgroundScheduleState.self, from: JSONEncoder().encode(history)), history)
    }

    func testSamplerReturnsExternalVolumesEvenIfHomeCapacityIsUnavailable() throws {
        let volumes = monitoringVolumes()
        let snapshot = try SystemMetricsSampler.sample(volumes: FixtureStorageVolumes(values: volumes), diskSpace: UnreadableHomeSpace())
        XCTAssertEqual(snapshot.storageVolumes, volumes)
        XCTAssertNil(snapshot.diskCapacity)
        XCTAssertNil(snapshot.diskAvailable)
        XCTAssertEqual(snapshot.cpuTicks.count, 4)
        XCTAssertGreaterThan(snapshot.physicalMemory, 0)
    }

    func testPeerRequirementsRejectUntrustedIdentifierSyntax() throws {
        XCTAssertNil(BackgroundClientIdentity.requirement(identifier: "bad\" or true", team: "TEAM123"))
        XCTAssertNil(BackgroundClientIdentity.requirement(identifier: "com.example.app", team: "bad team"))
        let value = try XCTUnwrap(BackgroundClientIdentity.requirement(identifier: "com.example.app", team: "TEAM123"))
        XCTAssertTrue(value.contains("anchor apple generic")); XCTAssertTrue(value.contains("TEAM123"))
    }

    func testAgentPackagingSeparatesTaskStorageAndUsesSandboxGroupMachService() throws {
        let group = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "MacoBackgroundGroupIdentifier") as? String)
        let calendarGroup = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "MacoAppGroupIdentifier") as? String)
        XCTAssertNotEqual(group, calendarGroup)
        let root = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchAgents")
        let agent = try XCTUnwrap(Bundle(url: root.appendingPathComponent("MacoBackgroundAgent.app")))
        XCTAssertEqual(agent.object(forInfoDictionaryKey: "MacoBackgroundGroupIdentifier") as? String, group)
        XCTAssertNil(agent.object(forInfoDictionaryKey: "MacoAppGroupIdentifier"))
        XCTAssertEqual(agent.object(forInfoDictionaryKey: "MacoParentBundleIdentifier") as? String, Bundle.main.bundleIdentifier)
        let data = try Data(contentsOf: root.appendingPathComponent("com.chenbitao.maco.background-agent.plist"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual((plist["MachServices"] as? [String: Bool])?[group + ".background-agent"], true)
        let relative = try XCTUnwrap(plist["BundleProgram"] as? String)
        XCTAssertTrue(relative.hasPrefix("Contents/Library/LaunchAgents/"))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: Bundle.main.bundleURL.appendingPathComponent(relative).path))
    }

    private func fixture(_ ticks: [UInt32]) -> BackgroundSystemSnapshot {
        .init(timestamp: Date(), workerPID: 7, cpuTicks: ticks, physicalMemory: 100, activeMemory: 50,
              diskCapacity: 1000, diskAvailable: 400, loadAverage: 1)
    }
}

@MainActor
final class BackgroundMetricsViewModelTests: XCTestCase {
    func testRefreshUpdatesEveryVolumeAndRemovesDisconnectedDisks() async throws {
        var first = BackgroundSystemSnapshot(timestamp: Date(), workerPID: 8, cpuTicks: [1, 1, 8, 0], physicalMemory: 100,
                                             activeMemory: 40, diskCapacity: 1000, diskAvailable: 500, loadAverage: 1)
        first.storageVolumes = monitoringVolumes()
        var second = first
        second.storageVolumes = [StorageVolume(id: "external", url: URL(fileURLWithPath: "/Volumes/External"), name: "External",
                                 isInternal: false, isReadOnly: false, format: "APFS", space: .init(capacity: 2000, available: 700))]
        var third = second; third.storageVolumes = []
        let model = SystemMonitorViewModel(provider: FixtureMetrics(values: [.success(first), .success(second), .success(third)]))
        await model.refresh()
        XCTAssertEqual(model.storageVolumes.map(\.id), ["internal", "external", "unavailable"])
        XCTAssertNil(model.storageVolumes.last?.used)
        await model.refresh()
        let external = try XCTUnwrap(model.storageVolumes.first)
        XCTAssertEqual(external.space.capacity, 2000)
        XCTAssertEqual(external.space.available, 700)
        XCTAssertEqual(external.used, 1300)
        await model.refresh()
        XCTAssertTrue(model.storageVolumes.isEmpty)
    }

    func testOlderServiceResponseKeepsKnownHomeCapacityWithoutInventingExternalDisks() async {
        let old = BackgroundSystemSnapshot(timestamp: Date(), workerPID: 8, cpuTicks: [1, 1, 8, 0], physicalMemory: 100,
                                           activeMemory: 40, diskCapacity: 1000, diskAvailable: 500, loadAverage: 1)
        let model = SystemMonitorViewModel(provider: FixtureMetrics(values: [.success(old)]))
        await model.refresh()
        XCTAssertEqual(model.storageVolumes.count, 1)
        XCTAssertEqual(model.storageVolumes.first?.space.capacity, 1000)
        XCTAssertEqual(model.storageVolumes.first?.used, 500)
        XCTAssertNil(model.storageVolumes.first?.isInternal)
    }

    func testManualRefreshDoesNotOverlapPeriodicSampling() async {
        let provider = GatedMetrics()
        let model = SystemMonitorViewModel(provider: provider)
        let pending = Task { await model.refresh() }
        for _ in 0..<100 { if await provider.calls > 0 { break }; await Task.yield() }
        await model.refresh()
        let calls = await provider.calls; XCTAssertEqual(calls, 1)
        await provider.release(); await pending.value
        XCTAssertNotNil(model.snapshot)
    }
    func testSamplingRetainsLastValueOnFailureAndIgnoresCancelledResult() async {
        let first = BackgroundSystemSnapshot(timestamp: Date(), workerPID: 8, cpuTicks: [1, 1, 8, 0], physicalMemory: 100, activeMemory: 40, diskCapacity: 1000, diskAvailable: 500, loadAverage: 1)
        var second = first; second.cpuTicks = [3, 2, 15, 0]
        let provider = FixtureMetrics(values: [.success(first), .success(second), .failure(BackgroundTaskError.invalidConfiguration)])
        let model = SystemMonitorViewModel(provider: provider)
        await model.refresh(); XCTAssertNil(model.cpuUsage)
        await model.refresh(); XCTAssertEqual(model.cpuUsage, 0.3)
        await model.refresh(); XCTAssertEqual(model.snapshot, second); XCTAssertNotNil(model.error)
        let cancelled = SystemMonitorViewModel(provider: FixtureMetrics(values: [.success(first)]))
        let task = Task { await cancelled.refresh() }; task.cancel(); await task.value
        XCTAssertNil(cancelled.snapshot)
    }
}
private func monitoringVolumes() -> [StorageVolume] {
    [StorageVolume(id: "internal", url: URL(fileURLWithPath: "/"), name: "Internal", isInternal: true, isReadOnly: false,
                   format: "APFS", space: .init(capacity: 1000, available: 500)),
     StorageVolume(id: "external", url: URL(fileURLWithPath: "/Volumes/External"), name: "External", isInternal: false,
                   isReadOnly: true, format: "ExFAT", space: .init(capacity: 2000, available: 1000)),
     StorageVolume(id: "unavailable", url: URL(fileURLWithPath: "/Volumes/Unavailable"), name: "Unavailable", isInternal: false,
                   isReadOnly: nil, format: nil, space: .init(capacity: nil, available: nil))]
}

private struct FixtureStorageVolumes: StorageVolumesProviding {
    var values: [StorageVolume]
    func storageVolumes() -> [StorageVolume] { values }
}

private struct UnreadableHomeSpace: DiskSpaceProviding {
    func space(at url: URL) throws -> DiskSpace { throw CocoaError(.fileReadNoPermission) }
}

private actor FixtureMetrics: BackgroundMetricsProviding {
    var values: [Result<BackgroundSystemSnapshot, Error>]
    init(values: [Result<BackgroundSystemSnapshot, Error>]) { self.values = values }
    func fetch() async throws -> BackgroundSystemSnapshot { try values.removeFirst().get() }
}

final class VerificationSessionTests: XCTestCase {
    func testBaselineRemainsImmutableAndTransfersAllContentAndMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("data"), target = root.appendingPathComponent("external")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let file = source.appendingPathComponent("file"); try Data("original".utf8).write(to: file)
        let request = MigrationRequest(application: .init(name: "Fixture", bundleIdentifier: "fixture", path: ""), sourceParent: .init(path: root.path, bookmark: nil), directoryName: "data", targetRoot: .init(path: target.path, bookmark: nil))
        let record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .preparing)
        let (manifest, session) = try await MigrationVerificationSession.open(source, record: record, budget: .testing(), progress: { _, _ in }, check: {})
        defer { session.close() }
        let reference = try JSONDecoder().decode(MigrationManifestIndex.Reference.self, from: JSONEncoder().encode(manifest.index.reference()))
        XCTAssertEqual(try MigrationManifest.open(reference, record: record), manifest)
        try await session.verify(source, progress: { _, _ in })
        try Data("modified".utf8).write(to: file)
        do { try await session.verify(source, progress: { _, _ in }); XCTFail("Changed contents passed verification") }
        catch { XCTAssertTrue(error.localizedDescription.contains("file")) }
        XCTAssertEqual(try MigrationVerificationRole.resolve(record.source, record: record, follow: true), .sourceViaLink)
        XCTAssertThrowsError(try MigrationVerificationRole.resolve(root.appendingPathComponent("unrelated"), record: record))
    }
}

private actor GatedMetrics: BackgroundMetricsProviding {
    private var continuation: CheckedContinuation<BackgroundSystemSnapshot, Never>?
    private(set) var calls = 0
    func fetch() async throws -> BackgroundSystemSnapshot {
        calls += 1
        return await withCheckedContinuation { continuation = $0 }
    }
    func release() {
        continuation?.resume(returning: .init(timestamp: Date(), workerPID: 1, cpuTicks: [1, 1, 1, 1], physicalMemory: 100, activeMemory: 20, diskCapacity: 100, diskAvailable: 50, loadAverage: 0))
        continuation = nil
    }
}
