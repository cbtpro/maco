#if DEBUG
import XCTest
@testable import Maco

@MainActor
final class PreviewFixturesTests: XCTestCase {
    func testNetworkPreviewDoesNotUseSystemIntegration() async {
        let store = PreviewFixtures.network()
        let originalCount = store.checkResults.count
        await store.runChecks(force: true)
        XCTAssertEqual(store.checkResults.count, originalCount + 1)
        XCTAssertEqual(store.currentLatencyMs, 24)
        let webhookResult = await store.testWebhookURL(url: "https://example.invalid", type: .dingtalk)
        XCTAssertFalse(webhookResult)
        let tcpResult = await store.checkTCP(address: "127.0.0.1:80")
        let httpResult = await store.checkHTTP(address: "https://example.invalid")
        let pingResult = await store.ping(address: "127.0.0.1", count: 1, timeout: 1)
        XCTAssertFalse(tcpResult.online)
        XCTAssertFalse(httpResult.online)
        XCTAssertNil(pingResult)
        store.setLaunchAtLogin(true)
        XCTAssertFalse(store.launchAtLoginEnabled)
    }

    func testCalendarPreviewsUseIndependentInMemoryData() {
        let first = PreviewFixtures.calendar()
        let second = PreviewFixtures.calendar()
        let initialCount = second.events.count
        let start = first.selectedDate
        let draft = NewCalendarEvent(title: "预览测试", calendarID: "work",
                                     start: start, end: start.addingTimeInterval(3600),
                                     isAllDay: false, location: "", notes: "", url: "",
                                     recurrence: .none, recurrenceEnd: nil, alertOffsets: [])
        XCTAssertTrue(first.create(draft))
        XCTAssertTrue(first.events.contains { $0.title == "预览测试" })
        XCTAssertEqual(second.events.count, initialCount)
        XCTAssertFalse(second.events.contains { $0.title == "预览测试" })
    }
}
#endif
