import Foundation
import XCTest
@testable import Maco

@MainActor
private final class FakeCalendarService: CalendarServing {
    var access: CalendarAccess = .notDetermined
    var requests = 0
    var fetches = 0
    var requestedIDs = Set<String>()
    var items: [CalendarEntry] = []
    var created: NewCalendarEvent?
    var deleted: (CalendarEntry, CalendarDeleteSpan)?
    var createError: Error?
    var sources = [
        CalendarSource(id: "a", title: "工作", source: "本地", colorHex: "FF0000", canWrite: true),
        CalendarSource(id: "b", title: "假日", source: "本地", colorHex: "0000FF", canWrite: false)
    ]

    func requestAccess() async throws -> Bool {
        requests += 1
        access = .authorized
        return true
    }
    func calendars() -> [CalendarSource] { sources }
    func events(from: Date, to: Date, calendarIDs: Set<String>) -> [CalendarEntry] {
        fetches += 1
        requestedIDs = calendarIDs
        return items.filter { calendarIDs.contains($0.calendarID) && $0.start < to && $0.end > from }
    }
    func create(_ event: NewCalendarEvent) throws {
        if let createError { throw createError }
        created = event
    }
    func delete(_ event: CalendarEntry, span: CalendarDeleteSpan) throws {
        deleted = (event, span)
    }
}

@MainActor
final class CalendarTests: XCTestCase {
    func testGridHonorsWeekStartAcrossLeapMonth() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        calendar.firstWeekday = 2
        let february = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 2, day: 15)))
        let grid = CalendarGrid(month: february, calendar: calendar)
        XCTAssertEqual(grid.days.count, 42)
        XCTAssertEqual(calendar.component(.weekday, from: grid.days[0]), 2)
        XCTAssertTrue(grid.days.contains { calendar.component(.month, from: $0) == 2 && calendar.component(.day, from: $0) == 29 })
    }

    func testPermissionIsNotRequestedUntilUserAction() async {
        let suite = "MacoCalendarTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = FakeCalendarService()
        let model = CalendarViewModel(service: service, defaults: defaults, observeSystemChanges: false)
        model.refresh()
        XCTAssertEqual(service.requests, 0)
        XCTAssertEqual(service.fetches, 0)
        await model.requestAccess()
        XCTAssertEqual(service.requests, 1)
        XCTAssertEqual(model.access, .authorized)
        XCTAssertEqual(model.selectedCalendarIDs, ["a", "b"])
    }

    func testSelectionPersistsAndEmptySelectionStaysEmpty() {
        let suite = "MacoCalendarTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = FakeCalendarService()
        service.access = .authorized
        let model = CalendarViewModel(service: service, defaults: defaults, observeSystemChanges: false)
        model.refresh()
        model.setCalendar("a", selected: false)
        model.setCalendar("b", selected: false)
        XCTAssertTrue(service.requestedIDs.isEmpty)
        let reloaded = CalendarViewModel(service: service, defaults: defaults, observeSystemChanges: false)
        reloaded.refresh()
        XCTAssertTrue(reloaded.selectedCalendarIDs.isEmpty)
        service.access = .denied
        reloaded.refresh()
        XCTAssertTrue(reloaded.events.isEmpty)
        XCTAssertEqual(reloaded.access, .denied)
    }

    func testEventsRespectExclusiveMidnightEnd() throws {
        let suite = "MacoCalendarTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = FakeCalendarService()
        service.access = .authorized
        let model = CalendarViewModel(service: service, defaults: defaults, observeSystemChanges: false)
        let first = model.calendar.startOfDay(for: Date())
        let second = try XCTUnwrap(model.calendar.date(byAdding: .day, value: 1, to: first))
        let third = try XCTUnwrap(model.calendar.date(byAdding: .day, value: 2, to: first))
        let event = CalendarEntry(id: "event", title: "跨日", start: first, end: second, isAllDay: true,
                                  calendarID: "a", calendarTitle: "工作", colorHex: "FF0000",
                                  location: nil, notes: nil, url: nil, isRecurring: false, canDelete: true)
        service.items = [event]
        model.select(first)
        XCTAssertEqual(model.events(on: first).count, 1)
        XCTAssertTrue(model.events(on: second).isEmpty)
        XCTAssertTrue(model.events(on: third).isEmpty)
    }

    func testCreateAndRecurringDeleteUseExplicitSpan() {
        let suite = "MacoCalendarTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = FakeCalendarService()
        service.access = .authorized
        let model = CalendarViewModel(service: service, defaults: defaults, observeSystemChanges: false)
        let now = Date()
        let draft = NewCalendarEvent(title: "测试", calendarID: "a", start: now,
                                     end: now.addingTimeInterval(3600), isAllDay: false,
                                     location: "", notes: "", url: "", recurrence: .weekly,
                                     recurrenceEnd: nil, alertOffsets: [-900])
        XCTAssertTrue(model.create(draft))
        XCTAssertEqual(service.created?.title, "测试")
        service.createError = CalendarError.readOnly
        XCTAssertFalse(model.create(draft))
        XCTAssertEqual(model.errorMessage, CalendarError.readOnly.localizedDescription)

        let event = CalendarEntry(id: "repeat", title: "重复", start: now, end: now.addingTimeInterval(3600),
                                  isAllDay: false, calendarID: "a", calendarTitle: "工作", colorHex: "FF0000",
                                  location: nil, notes: nil, url: nil, isRecurring: true, canDelete: true)
        model.delete(event, span: .future)
        XCTAssertEqual(service.deleted?.0.id, "repeat")
        XCTAssertEqual(service.deleted?.1, .future)
    }
}
