import XCTest
import AppKit
import Combine
@testable import Maco

private final class StubOverviewProvider: SystemOverviewProviding {
    var result = SystemOverview(
        operatingSystem: "Test OS",
        physicalMemory: 16,
        volumes: [overviewVolume("internal", internalDisk: true)]
    )

    func fetch() -> SystemOverview { result }
}

private func overviewVolume(_ id: String, internalDisk: Bool?, capacity: Int64? = 100, available: Int64? = 40,
                            readOnly: Bool = false, format: String = "APFS") -> StorageVolume {
    StorageVolume(id: id, url: URL(fileURLWithPath: internalDisk == true ? "/" : "/Volumes/" + id), name: id,
                  isInternal: internalDisk, isReadOnly: readOnly, format: format,
                  space: .init(capacity: capacity, available: available))
}

@MainActor
final class OverviewViewModelTests: XCTestCase {
    func testLoadsAndRefreshesFromProvider() {
        let provider = StubOverviewProvider()
        let viewModel = OverviewViewModel(provider: provider)
        XCTAssertEqual(viewModel.overview.volumes.first?.space.available, 40)

        provider.result = SystemOverview(
            operatingSystem: "Updated OS",
            physicalMemory: 32,
            volumes: [overviewVolume("internal", internalDisk: true), overviewVolume("external", internalDisk: false)]
        )
        viewModel.refresh()
        XCTAssertEqual(viewModel.overview.operatingSystem, "Updated OS")
        XCTAssertEqual(viewModel.overview.volumes.map(\.id), ["internal", "external"])
        provider.result = SystemOverview(operatingSystem: "Updated OS", physicalMemory: 32,
                                        volumes: [overviewVolume("internal", internalDisk: true)])
        viewModel.refresh()
        XCTAssertEqual(viewModel.overview.volumes.map(\.id), ["internal"])
    }

    func testMountedUnmountedAndRenamedVolumesAutomaticallyRefresh() async {
        let provider = StubOverviewProvider()
        let notifications = NotificationCenter()
        let viewModel = OverviewViewModel(provider: provider, workspaceNotifications: notifications)
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didRenameVolumeNotification, NSWorkspace.didUnmountNotification] {
            let updated = expectation(description: name.rawValue)
            let subscription = viewModel.$overview.dropFirst().sink { _ in updated.fulfill() }
            provider.result = SystemOverview(operatingSystem: name.rawValue, physicalMemory: 32,
                                            volumes: [overviewVolume(name.rawValue, internalDisk: false)])
            notifications.post(name: name, object: nil)
            await fulfillment(of: [updated], timeout: 2)
            XCTAssertEqual(viewModel.overview.operatingSystem, name.rawValue)
            subscription.cancel()
        }
    }

    func testUnavailableStorageIsNotReportedAsZero() {
        XCTAssertEqual(OverviewViewModel.storageString(nil), L10n.tr("不可用"))
        XCTAssertEqual(OverviewViewModel.storageString(-1), L10n.tr("不可用"))
        XCTAssertNotEqual(OverviewViewModel.storageString(0), L10n.tr("不可用"))
    }

    func testCoordinatorStartsAtOverview() {
        XCTAssertEqual(AppCoordinator().selection, .overview)
    }

    func testCapacityHistoryPersistsWithoutTouchingOtherSettings() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = StubOverviewProvider()
        let model = OverviewViewModel(provider: provider, historyDirectory: directory)
        XCTAssertEqual(model.capacityHistory.last?.available, 40)
        provider.result = .init(operatingSystem: "OS", physicalMemory: 16,
                                volumes: [overviewVolume("internal", internalDisk: true, available: 55)])
        model.refresh()
        let restored = OverviewViewModel(provider: provider, historyDirectory: directory)
        XCTAssertEqual(restored.capacityHistory.last?.available, 55)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["capacity-v1.json"])
    }

    func testCorruptHistoryIsRetainedAndDoesNotHideCurrentCapacity() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("capacity-v1.json")
        let original = Data("unreadable history".utf8)
        try original.write(to: file)
        let model = OverviewViewModel(provider: StubOverviewProvider(), historyDirectory: directory)
        model.refresh()
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertNotNil(model.historyNotice)
        XCTAssertEqual(model.overview.volumes.first?.space.available, 40)
        XCTAssertEqual(model.capacityHistory.count, 1)
    }
}

final class OverviewCapacityHistoryTests: XCTestCase {
    func testHourlyBucketsDoNotInventSamplesAndStayBounded() throws {
        var history = OverviewCapacityHistory()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<300 {
            history.record(volumeID: "internal", available: Int64(index), now: start.addingTimeInterval(Double(index) * 3600))
        }
        XCTAssertEqual(history.samples.count, 168)
        XCTAssertEqual(history.samples.last?.available, 299)
        let date = start.addingTimeInterval(299 * 3600 + 5)
        history.record(volumeID: "internal", available: 400, now: date)
        XCTAssertEqual(history.samples.count, 168)
        XCTAssertEqual(history.samples.last?.available, 400)
        try history.validate()
    }

    func testDiskIdentityAndClockChangesCannotMixUnrelatedHistory() throws {
        var history = OverviewCapacityHistory()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        history.record(volumeID: "first", available: 10, now: date)
        history.record(volumeID: "first", available: 20, now: date.addingTimeInterval(7200))
        XCTAssertEqual(history.samples.count, 2)
        history.record(volumeID: "replacement", available: 50, now: date)
        XCTAssertEqual(history.samples.count, 1)
        XCTAssertEqual(history.volumeID, "replacement")
        XCTAssertFalse(history.record(volumeID: "replacement", available: -1, now: date))
        try history.validate()
        var invalid = history; invalid.samples.append(invalid.samples[0])
        XCTAssertThrowsError(try invalid.validate())
    }

    func testGroupedNavigationKeepsRoutesSearchableAndUnique() {
        let visible = MacoNavigationGroup.sidebar.flatMap(\.sections)
        XCTAssertEqual(visible.count, Set(visible).count)
        for route in AppSection.allCases { XCTAssertTrue(route.matches(route.rawValue.uppercased())) }
        XCTAssertTrue(AppSection.calendar.matches("calendar"))
        XCTAssertTrue(AppSection.developer.matches("  developer  "))
        XCTAssertFalse(AppSection.overview.matches("unrelated-route"))
    }
}

private struct StubStorageVolumes: StorageVolumesProviding {
    var values: [StorageVolume]
    func storageVolumes() -> [StorageVolume] { values }
}

final class OverviewFileSystemServiceTests: XCTestCase {
    func testOverviewIncludesExternalReadOnlyAndNonAppleVolumesWithoutMigrationRequirements() {
        let volumes = [overviewVolume("internal", internalDisk: true),
                       overviewVolume("external", internalDisk: false, readOnly: true, format: "ExFAT"),
                       overviewVolume("unavailable", internalDisk: false, capacity: nil, available: nil)]
        let value = LocalSystemOverviewProvider(volumes: StubStorageVolumes(values: volumes)).fetch()
        XCTAssertEqual(value.volumes, volumes)
        XCTAssertNil(value.volumes.last?.used)
    }
    func testUnavailableVolumesDoNotPreventSystemOverview() {
        let value = LocalSystemOverviewProvider(volumes: StubStorageVolumes(values: [])).fetch()
        XCTAssertTrue(value.volumes.isEmpty)
        XCTAssertFalse(value.operatingSystem.isEmpty)
    }

    func testUsageHandlesFullEmptyUnknownAndInconsistentCapacity() {
        XCTAssertEqual(overviewVolume("full", internalDisk: false, available: 0).usedFraction, 1)
        XCTAssertEqual(overviewVolume("empty", internalDisk: false, available: 100).usedFraction, 0)
        XCTAssertEqual(overviewVolume("changed", internalDisk: false, available: 110).used, 0)
        XCTAssertNil(overviewVolume("zero", internalDisk: false, capacity: 0, available: 0).usedFraction)
        XCTAssertNil(overviewVolume("missing", internalDisk: false, available: nil).usedFraction)
        XCTAssertNil(overviewVolume("invalid", internalDisk: false, capacity: -1).used)
    }

    func testLocalInspectorListsVisibleLocalMountsIncludingExternalVolumes() throws {
        let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsLocalKey],
                                                           options: [.skipHiddenVolumes]) ?? []
        let actual = LocalVolumeInspector().storageVolumes()
        for url in mounted where (try? url.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == true {
            let value = try XCTUnwrap(actual.first { $0.url.standardizedFileURL == url.standardizedFileURL })
            XCTAssertFalse(value.name.isEmpty)
        }
        XCTAssertEqual(Set(actual.map(\.id)).count, actual.count)
    }
}
