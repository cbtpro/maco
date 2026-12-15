import Foundation
import XCTest
@testable import Maco

private func ioCounter(_ uptime: Double, read: UInt64 = 0, write: UInt64 = 0, device: UInt64 = 1) -> DiskIOCounter {
    .init(deviceID: device, deviceName: "disk0", uptime: uptime, bytesRead: read, bytesWritten: write)
}

private func ioSnapshot(_ uptime: Double, read: UInt64 = 0, write: UInt64 = 0) -> BackgroundSystemSnapshot {
    .init(timestamp: Date(), workerPID: 1, cpuTicks: [1, 1, 1, 1], physicalMemory: 100, activeMemory: 50,
          diskCapacity: 100, diskAvailable: 50, loadAverage: 1,
          diskIOCounters: ["volume": ioCounter(uptime, read: read, write: write)])
}

final class DiskIOTests: XCTestCase {
    func testTrendRetainsOnlyFiveMinutesAndCapsRapidRefreshes() throws {
        let rate = try XCTUnwrap(DiskIORate(current: ioCounter(2, read: 2000), previous: ioCounter(0)))
        var trend = DiskIOTrend()
        for index in 0..<1000 { trend.record(rate, at: Double(index), identity: "disk0") }
        XCTAssertEqual(trend.points.count, DiskIOTrend.maximumPoints)
        XCTAssertTrue(trend.points.allSatisfy { $0.uptime >= trend.latestUptime - DiskIOTrend.duration })
        trend.record(nil, at: 1400)
        XCTAssertTrue(trend.points.isEmpty)
    }

    func testTrendPreservesZerosButLeavesGapsAndResetsReconnectedDisks() throws {
        let zero = try XCTUnwrap(DiskIORate(current: ioCounter(2), previous: ioCounter(0)))
        var trend = DiskIOTrend()
        trend.record(zero, at: 10, identity: "disk0")
        trend.record(nil, at: 12)
        trend.record(nil, at: 14)
        trend.record(zero, at: 16, identity: "disk0")
        XCTAssertEqual(trend.points.count, 2)
        XCTAssertEqual(trend.points.first?.rate.readBytesPerSecond, 0)
        XCTAssertNotEqual(trend.points.first?.segment, trend.points.last?.segment)
        XCTAssertEqual(trend.nearest(to: 15)?.uptime, 16)
        trend.record(nil, at: 18, identity: "new-device")
        XCTAssertTrue(trend.points.isEmpty)
        trend.record(zero, at: 20, identity: "new-device")
        trend.record(zero, at: 20, identity: "new-device")
        XCTAssertEqual(trend.points.count, 1)
        trend.record(nil, at: 1)
        XCTAssertTrue(trend.points.isEmpty)
    }

    func testUnMountedDirectoryDoesNotInheritTheContainingDisksCounters() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("Maco-Ejected-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: path) }
        let volume = StorageVolume(id: "ejected", url: path, name: "Ejected", isInternal: false,
                                   isReadOnly: false, format: "APFS", space: .init(capacity: 100, available: 50))
        XCTAssertTrue(LocalDiskIOReader().counters(for: [volume]).isEmpty)
    }

    func testRatesUseByteDeltasAndMonotonicElapsedTime() throws {
        let value = try XCTUnwrap(DiskIORate(current: ioCounter(12.5, read: 6000, write: 1000),
                                            previous: ioCounter(10, read: 1000, write: 500)))
        XCTAssertEqual(value.readBytesPerSecond, 2000)
        XCTAssertEqual(value.writeBytesPerSecond, 200)
        let idle = try XCTUnwrap(DiskIORate(current: ioCounter(12), previous: ioCounter(10)))
        XCTAssertEqual(idle.readBytesPerSecond, 0)
        XCTAssertEqual(idle.writeBytesPerSecond, 0)
        let large = try XCTUnwrap(DiskIORate(current: ioCounter(12, read: UInt64.max - 100),
                                            previous: ioCounter(10, read: UInt64.max - 1100)))
        XCTAssertEqual(large.readBytesPerSecond, 500)
    }

    func testCounterResetReconnectionAndInvalidTimesDoNotProduceSpikes() {
        let before = ioCounter(10, read: 100, write: 100)
        for after in [ioCounter(12, read: 99, write: 101), ioCounter(12, read: 101, write: 99),
                      ioCounter(12, read: 101, write: 101, device: 2), ioCounter(10, read: 101, write: 101),
                      ioCounter(9, read: 101, write: 101), ioCounter(.infinity), ioCounter(.nan)] {
            XCTAssertNil(DiskIORate(current: after, previous: before))
        }
    }

    func testFirstMissingAndRestartedWorkerSamplesAreUnavailableRatherThanZero() {
        let first = ioSnapshot(10, read: 1000)
        XCTAssertTrue(first.diskIORates(since: nil).isEmpty)
        var next = ioSnapshot(12, read: 3000)
        next.diskIOCounters?["new-volume"] = ioCounter(12, read: 9000, device: 2)
        XCTAssertEqual(next.diskIORates(since: first).keys.sorted(), ["volume"])
        XCTAssertEqual(next.diskIORates(since: first)["volume"]?.readBytesPerSecond, 1000)
        next.workerPID = 2
        XCTAssertTrue(next.diskIORates(since: first).isEmpty)
        next.workerPID = 1; next.diskIOCounters = nil
        XCTAssertTrue(next.diskIORates(since: first).isEmpty)
    }

    func testWallClockChangesDoNotChangeRatesAndOldJSONStillDecodes() throws {
        let first = ioSnapshot(10, read: 1000)
        var next = ioSnapshot(12, read: 3000); next.timestamp = first.timestamp.addingTimeInterval(-86400)
        XCTAssertEqual(next.diskIORates(since: first)["volume"]?.readBytesPerSecond, 1000)
        let encoded = try JSONEncoder().encode(next)
        XCTAssertEqual(try JSONDecoder().decode(BackgroundSystemSnapshot.self, from: encoded), next)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any]); old.removeValue(forKey: "diskIOCounters")
        XCTAssertNil(try JSONDecoder().decode(BackgroundSystemSnapshot.self, from: JSONSerialization.data(withJSONObject: old)).diskIOCounters)
    }

    func testSamplerCarriesIOCountersForItsMountedVolumes() throws {
        let volume = StorageVolume(id: "volume", url: URL(fileURLWithPath: "/"), name: "Fixture", isInternal: true,
                                   isReadOnly: false, format: "APFS", space: .init(capacity: 100, available: 50))
        let counter = ioCounter(12, read: 3000)
        let result = try SystemMetricsSampler.sample(volumes: IOVolumes(values: [volume]), diskIO: FixedIO(counter: counter))
        XCTAssertEqual(result.storageVolumes, [volume])
        XCTAssertEqual(result.diskIOCounters, [volume.id: counter])
    }
}

@MainActor
final class DiskIOViewModelTests: XCTestCase {
    private let volume = StorageVolume(id: "volume", url: URL(fileURLWithPath: "/"), name: "Fixture", isInternal: true,
                                       isReadOnly: false, format: "APFS", space: .init(capacity: 100, available: 50))

    func testHistoryBreaksAcrossFailuresAndCounterResets() async {
        let provider = IOMetrics(values: [.success(ioSnapshot(10)), .success(ioSnapshot(12, read: 4000)),
                                        .failure(BackgroundTaskError.invalidConfiguration), .success(ioSnapshot(16, read: 8000)),
                                        .success(ioSnapshot(18, read: 10000)), .success(ioSnapshot(20))])
        let model = SystemMonitorViewModel(provider: provider, uptime: { 14 })
        await model.refresh(); await model.refresh()
        XCTAssertEqual(model.diskTrends[volume.id]?.points.count, 1)
        await model.refresh(); await model.refresh(); await model.refresh()
        let points = model.diskTrends[volume.id]?.points ?? []
        XCTAssertEqual(points.count, 2)
        XCTAssertNotEqual(points.first?.segment, points.last?.segment)
        await model.refresh()
        // The final response still contains this counter, so reset counts make a gap.
        XCTAssertEqual(model.diskTrends[volume.id]?.points.count, 2)
    }

    func testHistoriesRemainIndependentForEachVolumeAndDisappearOnEject() async {
        var first = ioSnapshot(10)
        first.diskIOCounters?["external"] = ioCounter(10, device: 2)
        var second = ioSnapshot(12, read: 4000)
        second.diskIOCounters?["external"] = ioCounter(12, read: 12000, device: 2)
        let third = ioSnapshot(14, read: 6000)
        let model = SystemMonitorViewModel(provider: IOMetrics(values: [.success(first), .success(second), .success(third)]))
        await model.refresh(); await model.refresh()
        XCTAssertEqual(model.diskTrends["volume"]?.points.first?.rate.readBytesPerSecond, 2000)
        XCTAssertEqual(model.diskTrends["external"]?.points.first?.rate.readBytesPerSecond, 6000)
        await model.refresh()
        XCTAssertNil(model.diskTrends["external"])
        XCTAssertEqual(model.diskTrends["volume"]?.points.count, 2)
    }

    func testWaitingActiveFailureAndRecoveryHaveDistinctStates() async {
        let provider = IOMetrics(values: [.success(ioSnapshot(10)), .success(ioSnapshot(12, read: 4000)),
                                        .failure(BackgroundTaskError.invalidConfiguration), .success(ioSnapshot(16, read: 9000)),
                                        .success(ioSnapshot(18, read: 11000))])
        let model = SystemMonitorViewModel(provider: provider)
        await model.refresh(); XCTAssertEqual(model.diskActivity(for: volume), .waiting)
        await model.refresh(); XCTAssertEqual(model.diskRates[volume.id]?.readBytesPerSecond, 2000)
        await model.refresh(); XCTAssertEqual(model.diskActivity(for: volume), .unavailable)
        await model.refresh(); XCTAssertEqual(model.diskActivity(for: volume), .waiting)
        await model.refresh(); XCTAssertEqual(model.diskRates[volume.id]?.readBytesPerSecond, 1000)
    }

    func testDisconnectedAndUnsupportedVolumesLosePreviousSpeed() async {
        let first = ioSnapshot(10)
        let second = ioSnapshot(12, read: 4000)
        var removed = ioSnapshot(14); removed.diskIOCounters = [:]
        let model = SystemMonitorViewModel(provider: IOMetrics(values: [.success(first), .success(second), .success(removed)]))
        await model.refresh(); await model.refresh()
        XCTAssertNotNil(model.diskRates[volume.id])
        await model.refresh()
        XCTAssertTrue(model.diskRates.isEmpty)
        XCTAssertEqual(model.diskActivity(for: volume), .unavailable)
    }

    func testLeavingMonitoringResetsTheBaseline() async {
        let model = SystemMonitorViewModel(provider: IOMetrics(values: [.success(ioSnapshot(10)), .success(ioSnapshot(12, read: 4000))]))
        let task = Task { await model.observe() }
        for _ in 0..<100 { if model.snapshot != nil { break }; await Task.yield() }
        XCTAssertNotNil(model.snapshot)
        task.cancel(); await task.value
        await model.refresh()
        XCTAssertEqual(model.diskActivity(for: volume), .waiting)
    }
}

private struct IOVolumes: StorageVolumesProviding {
    let values: [StorageVolume]
    func storageVolumes() -> [StorageVolume] { values }
}

private struct FixedIO: DiskIOProviding {
    let counter: DiskIOCounter
    func counters(for volumes: [StorageVolume]) -> [String: DiskIOCounter] {
        Dictionary(uniqueKeysWithValues: volumes.map { ($0.id, counter) })
    }
}

private actor IOMetrics: BackgroundMetricsProviding {
    var values: [Result<BackgroundSystemSnapshot, Error>]
    init(values: [Result<BackgroundSystemSnapshot, Error>]) { self.values = values }
    func fetch() async throws -> BackgroundSystemSnapshot { try values.removeFirst().get() }
}
