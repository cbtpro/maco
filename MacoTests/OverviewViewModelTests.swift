import XCTest
@testable import Maco

private final class StubOverviewProvider: SystemOverviewProviding {
    var result = SystemOverview(
        operatingSystem: "Test OS",
        physicalMemory: 16,
        diskCapacity: 100,
        diskAvailable: 40
    )

    func fetch() -> SystemOverview { result }
}

@MainActor
final class OverviewViewModelTests: XCTestCase {
    func testLoadsAndRefreshesFromProvider() {
        let provider = StubOverviewProvider()
        let viewModel = OverviewViewModel(provider: provider)
        XCTAssertEqual(viewModel.overview.diskAvailable, 40)

        provider.result = SystemOverview(
            operatingSystem: "Updated OS",
            physicalMemory: 32,
            diskCapacity: nil,
            diskAvailable: nil
        )
        viewModel.refresh()
        XCTAssertEqual(viewModel.overview.operatingSystem, "Updated OS")
        XCTAssertNil(viewModel.overview.diskAvailable)
    }

    func testUnavailableStorageIsNotReportedAsZero() {
        XCTAssertEqual(OverviewViewModel.storageString(nil), "不可用")
        XCTAssertEqual(OverviewViewModel.storageString(-1), "不可用")
        XCTAssertNotEqual(OverviewViewModel.storageString(0), "不可用")
    }

    func testCoordinatorStartsAtOverview() {
        XCTAssertEqual(AppCoordinator().selection, .overview)
    }
}
