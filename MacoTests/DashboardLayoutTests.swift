import XCTest
@testable import Maco

@MainActor
final class DashboardLayoutTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!
    private let cards: [DashboardCardDescriptor] = [
        .init(id: "disk:a", title: "Internal"), .init(id: "disk:b", title: "External"),
        .init(id: "resources", title: "Resources"), .init(id: "ai", title: "AI", fullWidth: true)]
    override func setUp() {
        super.setUp(); suite = "MacoDashboardTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)!
    }
    override func tearDown() { defaults.removePersistentDomain(forName: suite); defaults = nil; super.tearDown() }

    func testCustomizationSurvivesRelaunchAndPagesAreIndependent() {
        let model = DashboardLayoutModel(page: "overview", defaults: defaults)
        model.reconcile(cards)
        model.move("resources", before: "disk:a")
        model.setHidden("disk:b", true); model.setFullWidth("disk:a", true)
        model.setColumns(3); model.setCompact(true)
        let relaunched = DashboardLayoutModel(page: "overview", defaults: defaults)
        relaunched.reconcile(cards)
        XCTAssertEqual(relaunched.state, model.state)
        XCTAssertEqual(relaunched.visible.map(\.id), ["resources", "disk:a", "ai"])
        XCTAssertFalse(relaunched.editing)
        let monitoring = DashboardLayoutModel(page: "monitoring", defaults: defaults)
        monitoring.reconcile(cards)
        XCTAssertEqual(monitoring.state.order, cards.map(\.id))
        XCTAssertTrue(monitoring.state.hidden.isEmpty)
    }
    func testEjectedAndRenamedDiskRetainsItsPreferences() {
        let model = DashboardLayoutModel(page: "overview", defaults: defaults)
        model.reconcile(cards); model.move("disk:b", before: "disk:a"); model.setHidden("disk:b", true)
        let saved = model.state
        model.reconcile(cards.filter { $0.id != "disk:b" })
        XCTAssertEqual(model.state, saved)
        var renamed = cards; renamed[1] = .init(id: "disk:b", title: "Renamed SSD")
        model.reconcile(renamed)
        XCTAssertEqual(model.state, saved)
        XCTAssertEqual(model.hidden.first?.title, "Renamed SSD")
    }
    func testNewDiskIsInsertedByDefaultLocationWithoutResettingCustomOrder() {
        let model = DashboardLayoutModel(page: "overview", defaults: defaults)
        model.reconcile(cards); model.move("ai", before: "resources")
        var expanded = cards; expanded.insert(.init(id: "disk:new", title: "New SSD"), at: 2)
        model.reconcile(expanded)
        XCTAssertEqual(model.state.order, ["disk:a", "disk:b", "ai", "disk:new", "resources"])
        XCTAssertTrue(model.state.fullWidth.contains("ai"))
    }
    func testDropRequiresEditModeAndTheSamePageSession() {
        let model = DashboardLayoutModel(page: "overview", defaults: defaults)
        let other = DashboardLayoutModel(page: "monitoring", defaults: defaults)
        model.reconcile(cards); other.reconcile(cards)
        XCTAssertFalse(model.acceptDrop(model.dragPayload("disk:b"), before: "disk:a"))
        model.editing = true
        XCTAssertFalse(model.acceptDrop(other.dragPayload("disk:b"), before: "disk:a"))
        XCTAssertFalse(model.acceptDrop("disk:b", before: "disk:a"))
        XCTAssertTrue(model.acceptDrop(model.dragPayload("disk:b"), before: "disk:a"))
        XCTAssertEqual(model.visible.first?.id, "disk:b")
    }
    func testCorruptSettingsArePreservedUntilExplicitReset() {
        let bytes = Data("corrupt preferences".utf8)
        defaults.set(bytes, forKey: "maco.dashboard.overview.v1")
        let model = DashboardLayoutModel(page: "overview", defaults: defaults)
        model.reconcile(cards); model.setHidden("disk:a", true)
        XCTAssertFalse(model.canEdit); XCTAssertNotNil(model.notice)
        XCTAssertEqual(defaults.data(forKey: model.key), bytes)
        model.reset()
        XCTAssertTrue(model.canEdit); XCTAssertTrue(model.state.hidden.isEmpty)
        XCTAssertEqual(model.visible.map(\.id), cards.map(\.id))
        XCTAssertNotEqual(defaults.data(forKey: model.key), bytes)
    }
    func testAllCardsCanBeRestoredAfterHidingEverything() {
        let model = DashboardLayoutModel(page: "overview", defaults: defaults)
        model.reconcile(cards)
        for card in cards { model.setHidden(card.id, true) }
        XCTAssertTrue(model.visible.isEmpty); XCTAssertEqual(model.hidden.count, cards.count)
        model.setHidden("disk:b", false)
        XCTAssertEqual(model.visible.map(\.id), ["disk:b"])
        model.reset()
        XCTAssertEqual(model.state.fullWidth, ["ai"])
        XCTAssertEqual(model.visible.count, cards.count)
    }
    func testRejectsInvalidWidthsAndDuplicateIDs() throws {
        let model = DashboardLayoutModel(page: "overview", defaults: defaults)
        model.reconcile(cards); let state = model.state
        model.setColumns(0); model.setColumns(99)
        XCTAssertEqual(model.state, state)
        var bad = DashboardLayoutState(); bad.order = ["same", "same"]
        XCTAssertFalse(bad.isValid)
        bad.order = ["a"]; bad.hidden = ["unknown"]
        XCTAssertFalse(bad.isValid)
    }
}

final class DashboardGridTests: XCTestCase {
    func testMixedWidthsStartNewRowsWithoutOverlapAndAlignBottomEdges() {
        let frames = DashboardGrid.frames(width: 1000, columns: 2, spacing: 20, full: [false, false, true, false]) { index, _ in
            [100.0, 180.0, 240.0, 80.0][index]
        }
        XCTAssertEqual(frames[0].height, 180); XCTAssertEqual(frames[1].height, 180)
        XCTAssertEqual(frames[2], CGRect(x: 0, y: 200, width: 1000, height: 240))
        XCTAssertEqual(frames[3].minY, 460)
        for i in frames.indices {
            XCTAssertGreaterThanOrEqual(frames[i].minX, 0); XCTAssertLessThanOrEqual(frames[i].maxX, 1000)
            for j in frames.indices where i < j { XCTAssertFalse(frames[i].intersects(frames[j])) }
        }
    }
    func testNarrowWindowCollapsesToOneColumnWithoutChangingSavedPreference() {
        XCTAssertEqual(DashboardGrid.columnCount(width: 570, preferred: 3), 1)
        XCTAssertEqual(DashboardGrid.columnCount(width: 1000, preferred: 3), 3)
        XCTAssertEqual(DashboardGrid.columnCount(width: 1000, preferred: 2), 2)
        XCTAssertEqual(DashboardGrid.columnCount(width: 0, preferred: 2), 1)
        let frames = DashboardGrid.frames(width: 570, columns: 1, spacing: 12, full: [false, true]) { _, width in width / 2 }
        XCTAssertEqual(frames.map(\.width), [570, 570]); XCTAssertEqual(frames[1].minY, 297)
    }
}
