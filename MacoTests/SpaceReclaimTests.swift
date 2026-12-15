import XCTest
@testable import Maco

@MainActor
final class SpaceReclaimTests: XCTestCase {
    func testEveryNavigationTargetExistsAndAllActionsAreInspectionOrNavigation() throws {
        let plans = SpaceReclaimCatalog.plans()
        XCTAssertEqual(Set(plans.map(\.id)).count, plans.count)
        XCTAssertEqual(Set(plans.map(\.category)), Set(SpaceReclaimCategory.allCases))
        let commands = Set(CleanupCommandViewModel.catalog().map(\.id))
        for plan in plans {
            XCTAssertFalse(plan.actions.isEmpty, plan.id)
            for action in plan.actions {
                if case .route(.command(let id)) = action { XCTAssertTrue(commands.contains(id), id) }
                if case .inspect(let command) = action {
                    XCTAssertTrue(["/usr/bin/tmutil listlocalsnapshots /", "sudo /usr/sbin/lsof +L1"].contains(command))
                }
            }
        }
    }
    func testInspectionOnlyCopiesAndWritesMetadataLog() throws {
        var copied: [String] = [], opened: [URL] = [], events: [(String, [String: Any])] = []
        let model = SpaceReclaimViewModel(openURL: { opened.append($0); return true }, copyText: { copied.append($0); return true }, log: { events.append(($0, $1)) })
        model.selectedID = "snapshots"
        let action = try XCTUnwrap(model.selected?.actions.first)
        model.perform(action) { _ in XCTFail("An inspection must not navigate") }
        XCTAssertEqual(copied, ["/usr/bin/tmutil listlocalsnapshots /"])
        XCTAssertTrue(opened.isEmpty)
        XCTAssertNotNil(model.feedback)
        XCTAssertEqual(events.first?.0, "storage.plan_action")
        XCTAssertEqual(Set(try XCTUnwrap(events.first?.1).keys), ["planID", "action"])
        model.selectedID = "trash"
        model.perform(action) { _ in XCTFail("Stale action must be ignored") }
        XCTAssertEqual(copied.count, 1)
    }
    func testOpenFailuresAndRouteDoNotClaimSpaceWasReclaimed() throws {
        var routed: [SpaceReclaimRoute] = []
        let model = SpaceReclaimViewModel(openURL: { _ in false }, applicationURL: { _ in nil }, copyText: { _ in false }, log: { _, _ in })
        model.selectedID = "photos-move"
        model.perform(try XCTUnwrap(model.selected?.actions.first)) { routed.append($0) }
        XCTAssertNotNil(model.error)
        XCTAssertNil(model.feedback)
        model.selectedID = "xcode-archives"
        model.perform(try XCTUnwrap(model.selected?.actions.first)) { routed.append($0) }
        XCTAssertEqual(routed, [.migration])
        XCTAssertNil(model.error)
        model.selectedID = "open-deleted"
        model.perform(try XCTUnwrap(model.selected?.actions.first)) { _ in XCTFail() }
        XCTAssertNotNil(model.error)
        XCTAssertNil(model.feedback)
    }
    func testFilteringSelectsOnlyVisiblePlansAndFolderPathsUseAccountHome() throws {
        let model = SpaceReclaimViewModel(log: { _, _ in })
        model.category = .system
        model.query = "Time Machine"
        XCTAssertEqual(model.rows.map(\.id), ["snapshots", "system-data"])
        XCTAssertEqual(model.selectedID, "snapshots")
        model.query = "not-a-real-plan-12345"
        XCTAssertNil(model.selectedID)
        let home = URL(fileURLWithPath: "/Users/fixture 'quote'")
        XCTAssertEqual(SpaceReclaimAction.folder("Downloads").url(home: home, application: { _ in nil })?.path, "/Users/fixture 'quote'/Downloads")
        XCTAssertEqual(SpaceReclaimAction.folder("/Applications").url(home: home, application: { _ in nil })?.path, "/Applications")
        XCTAssertNil(SpaceReclaimAction.application("missing.app").url(home: home, application: { _ in nil }))
    }
    func testCommandRouteClearsPriorCategoryAndSearch() {
        let model = CleanupCommandViewModel()
        model.category = .builds; model.query = "flutter"
        model.showCommand("podman")
        XCTAssertNil(model.category)
        XCTAssertEqual(model.rows.map(\.id), ["podman"])
        XCTAssertEqual(model.selectedID, "podman")
        model.showCommand("unknown")
        XCTAssertEqual(model.selectedID, "podman")
    }
}
