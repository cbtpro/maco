import EventKit
import Combine
import XCTest
@testable import Maco

@MainActor
private final class FakeReminders: RemindersServing {
    var access: CalendarAccess = .notDetermined
    var requestCount = 0
    var fetchCount = 0
    var saved: (ReminderEntry, Bool)?
    var items: [ReminderEntry] = []

    func requestAccess() async throws -> Bool { requestCount += 1; access = .authorized; return true }
    func lists() -> [CalendarSource] {
        [CalendarSource(id: "list", title: "测试", source: "本地", colorHex: "007AFF", canWrite: true)]
    }
    func reminders(listIDs: Set<String>, from: Date, to: Date, showCompleted: Bool) async -> [ReminderEntry] {
        fetchCount += 1
        return items.filter { listIDs.contains($0.listID) && (showCompleted || !$0.isCompleted) }
    }
    func setCompleted(_ entry: ReminderEntry, completed: Bool) throws { saved = (entry, completed) }
}

@MainActor
final class CalendarUpdateTests: XCTestCase {
    func testMeetingLinksValidateHostAndPreserveSafeLinks() throws {
        let meeting = "https://teams.microsoft.com/l/meetup-join/example"
        var safe = URLComponents(string: "https://eur.safelinks.protection.outlook.com/")!
        safe.queryItems = [URLQueryItem(name: "url", value: meeting)]
        let safeURL = try XCTUnwrap(safe.url)
        XCTAssertEqual(MeetingLink.first(in: ["Join: \(safeURL.absoluteString)"]), safeURL)
        XCTAssertNotNil(MeetingLink.first(in: ["https://sub.zoom.us/j/123"]))
        XCTAssertNil(MeetingLink.first(in: ["https://zoom.us.attacker.example/j/123"]))
        XCTAssertNil(MeetingLink.first(in: ["https://attacker.example/zoom.us/j/123"]))
        safe.queryItems = [URLQueryItem(name: "url", value: "https://attacker.example/j/123")]
        XCTAssertNil(MeetingLink.first(in: [try XCTUnwrap(safe.url).absoluteString]))
        let teams = try XCTUnwrap(URL(string: "https://teams.microsoft.com/l/meetup-join/example%2F123?context=a%2Fb"))
        let appLink = MeetingLink.preferredURL(for: teams, clientAvailable: { $0 == "msteams" })
        XCTAssertEqual(appLink.scheme, "msteams")
        XCTAssertNil(appLink.host)
        XCTAssertTrue(appLink.absoluteString.contains("example%2F123"))
        XCTAssertEqual(MeetingLink.preferredURL(for: teams, clientAvailable: { _ in false }), teams)
        XCTAssertEqual(MeetingLink.preferredURL(for: safeURL, clientAvailable: { _ in true }), safeURL)
        XCTAssertNotNil(MeetingLink.first(in: ["https://bbb.example.org/room"]))
    }

    func testMultipleAlertsAreDeduplicatedAndBounded() {
        XCTAssertEqual(EventAlertOption.offsets([-300, -900, -300, -3600], allDay: false), [-300, -900])
        XCTAssertEqual(EventAlertOption.offsets([EventAlertOption.none, 32_400, -54_000], allDay: true), [32_400, -54_000])
        XCTAssertTrue(EventAlertOption.offsets([32_400], allDay: false).isEmpty)
    }

    func testCountdownUsesMonotonicTimeAndRestoresFutureDeadline() {
        let suite = "MacoCountdownTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var monotonic: TimeInterval = 100
        var wall = Date(timeIntervalSince1970: 1_700_000_000)
        let timer = CountdownTimer(defaults: defaults, effectsEnabled: false, schedulesTimer: false,
                                   monotonicNow: { monotonic }, wallNow: { wall })
        timer.durationMinutes = 1
        timer.start()
        XCTAssertEqual(timer.secondsRemaining, 60)
        wall.addTimeInterval(3000)
        monotonic += 20
        timer.tick()
        XCTAssertEqual(timer.secondsRemaining, 40)
        monotonic += 40
        timer.tick()
        XCTAssertFalse(timer.isRunning)
        XCTAssertNil(defaults.object(forKey: "calendar_countdown_end"))

        defaults.set(wall.addingTimeInterval(45), forKey: "calendar_countdown_end")
        let resumed = CountdownTimer(defaults: defaults, effectsEnabled: false, schedulesTimer: false,
                                     monotonicNow: { monotonic }, wallNow: { wall })
        XCTAssertTrue(resumed.isRunning)
        XCTAssertEqual(resumed.secondsRemaining, 45)
        resumed.cancel()
        XCTAssertFalse(resumed.isRunning)
    }

    func testReminderAccessIsIndependentAndOptIn() async {
        let suite = "MacoReminderTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = FakeReminders()
        let model = ReminderViewModel(service: service, defaults: defaults, observeSystemChanges: false)
        model.refresh()
        XCTAssertFalse(model.enabled)
        XCTAssertEqual(service.requestCount, 0)
        XCTAssertEqual(service.fetchCount, 0)
        await model.setEnabled(true)
        XCTAssertEqual(service.requestCount, 1)
        XCTAssertEqual(model.access, .authorized)
        XCTAssertEqual(model.selectedListIDs, ["list"])
        await model.setEnabled(false)
        XCTAssertTrue(model.reminders.isEmpty)
    }

    func testReminderOverdueFilteringAndFutureOccurrenceSafety() async {
        let suite = "MacoReminderTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = FakeReminders()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        let overdue = ReminderEntry(id: "old", reminderID: "r", title: "过期", dueDate: yesterday,
                                    hasTime: false, listID: "list", listTitle: "测试", isCompleted: false,
                                    isRecurring: true, isFutureOccurrence: false, canWrite: true)
        let future = ReminderEntry(id: "future", reminderID: "r", title: "未来", dueDate: tomorrow,
                                   hasTime: false, listID: "list", listTitle: "测试", isCompleted: false,
                                   isRecurring: true, isFutureOccurrence: true, canWrite: true)
        service.items = [overdue, future]
        let model = ReminderViewModel(service: service, defaults: defaults, observeSystemChanges: false)
        let loaded = expectation(description: "reminders loaded")
        let subscription = model.$reminders.dropFirst().sink { if $0.count == 2 { loaded.fulfill() } }
        await model.setEnabled(true)
        await fulfillment(of: [loaded], timeout: 2)
        subscription.cancel()
        XCTAssertEqual(model.overdue(now: today, calendar: calendar).map(\.id), ["old"])
        XCTAssertEqual(model.reminders(on: tomorrow, calendar: calendar).map(\.id), ["future"])
        XCTAssertEqual(model.dotColors(on: tomorrow, calendar: calendar), ["007AFF"])
        model.setListDot("list", visible: false)
        XCTAssertTrue(model.dotColors(on: tomorrow, calendar: calendar).isEmpty)
        model.setCompleted(future, completed: true)
        XCTAssertNil(service.saved)
        model.setCompleted(overdue, completed: true)
        XCTAssertEqual(service.saved?.0.id, "old")
        XCTAssertEqual(service.saved?.1, true)
    }

    func testReminderRecurrenceRespectsCountAndDST() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 9)))
        let end = try XCTUnwrap(calendar.date(byAdding: .day, value: 5, to: start))
        let rule = EKRecurrenceRule(recurrenceWith: .daily, interval: 1, end: EKRecurrenceEnd(occurrenceCount: 3))
        let occurrences = try XCTUnwrap(ReminderRecurrence.dates(for: rule, start: start, calendar: calendar, from: start, to: end))
        XCTAssertEqual(occurrences.count, 2)
        XCTAssertTrue(occurrences.allSatisfy { calendar.component(.hour, from: $0) == 9 })
        XCTAssertEqual(calendar.component(.day, from: occurrences[0]), 8)
    }

    func testOverdueRemindersRemainVisibleWhenBrowsingPastMonths() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let selectedEnd = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 2, day: 1)))
        let overdue = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 1)))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 1)))
        XCTAssertTrue(ReminderDateRange.includesCurrent(due: overdue, completed: false, end: selectedEnd, now: now, calendar: calendar))
        XCTAssertFalse(ReminderDateRange.includesCurrent(due: overdue, completed: true, end: selectedEnd, now: now, calendar: calendar))
    }
}
