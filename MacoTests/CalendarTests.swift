import Foundation
import XCTest
@testable import Maco

@MainActor
private final class FakeCalendarService: CalendarServing {
    var access: CalendarAccess = .notDetermined
    var requests = 0
    var requestResult = true
    var accessAfterRequest: CalendarAccess = .authorized
    var requestError: Error?
    var holdRequest = false
    var pendingRequest: CheckedContinuation<Bool, Error>?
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
        if let requestError { throw requestError }
        let result: Bool
        if holdRequest { result = try await withCheckedThrowingContinuation { pendingRequest = $0 } }
        else { result = requestResult }
        access = accessAfterRequest
        return result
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

extension CalendarTests {
    func testDateDecorationsPersistIndependentlyOfCalendarPermission() throws {
        let name = "MacoDecorationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let service = FakeCalendarService()
        let model = CalendarViewModel(service: service, defaults: defaults, observeSystemChanges: false)
        XCTAssertEqual(model.decorations, CalendarDecorationSettings())
        model.decorations.showSolarTerms = false
        model.decorations.showLunarDates = false
        let reloaded = CalendarViewModel(service: service, defaults: defaults, observeSystemChanges: false)
        XCTAssertEqual(reloaded.decorations, model.decorations)
        XCTAssertTrue(reloaded.decorations.showHolidays)
        XCTAssertEqual(service.requests, 0)
    }
}

extension CalendarTests {
    func testGrantedCalendarPermissionIsReusedAfterRecreatingViewModel() async throws {
        let name = "MacoPermissionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let service = FakeCalendarService()
        let first = CalendarViewModel(service: service, defaults: defaults, observeSystemChanges: false)
        await first.requestAccess()
        XCTAssertEqual(service.requests, 1)
        let reloaded = CalendarViewModel(service: service, defaults: defaults, observeSystemChanges: false)
        reloaded.refresh()
        await reloaded.requestAccess()
        await reloaded.requestAccess()
        XCTAssertEqual(service.requests, 1)
        XCTAssertEqual(reloaded.access, .authorized)
        XCTAssertEqual(reloaded.sources.count, 2)
        XCTAssertFalse(reloaded.isRequestingAccess)
    }

    func testConcurrentCalendarPermissionClicksProduceOneRequest() async {
        let service = FakeCalendarService()
        service.holdRequest = true
        let model = CalendarViewModel(service: service, observeSystemChanges: false)
        let first = Task { await model.requestAccess() }
        for _ in 0..<100 {
            if service.pendingRequest != nil { break }
            await Task.yield()
        }
        XCTAssertTrue(model.isRequestingAccess)
        await model.requestAccess()
        XCTAssertEqual(service.requests, 1)
        service.pendingRequest?.resume(returning: true)
        await first.value
        XCTAssertEqual(model.access, .authorized)
        XCTAssertFalse(model.isRequestingAccess)
    }

    func testUnconfirmedCalendarPermissionHasVisibleFailureAndCanRetry() async {
        let service = FakeCalendarService()
        service.requestResult = false
        service.accessAfterRequest = .notDetermined
        let model = CalendarViewModel(service: service, observeSystemChanges: false)
        await model.requestAccess()
        XCTAssertEqual(model.access, .notDetermined)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isRequestingAccess)
        service.requestResult = true
        service.accessAfterRequest = .authorized
        await model.requestAccess()
        XCTAssertEqual(service.requests, 2)
        XCTAssertEqual(model.access, .authorized)
        XCTAssertNil(model.errorMessage)
    }

    func testDeniedAndRestrictedCalendarPermissionDoNotReprompt() async {
        for state in [CalendarAccess.denied, .restricted] {
            let service = FakeCalendarService()
            service.access = state
            let model = CalendarViewModel(service: service, observeSystemChanges: false)
            await model.requestAccess()
            XCTAssertEqual(service.requests, 0)
            XCTAssertEqual(model.access, state)
            XCTAssertNotNil(model.errorMessage)
        }
    }

    func testWriteOnlyPermissionCanUpgradeToFullAccess() async {
        let service = FakeCalendarService()
        service.access = .writeOnly
        let model = CalendarViewModel(service: service, observeSystemChanges: false)
        await model.requestAccess()
        XCTAssertEqual(service.requests, 1)
        XCTAssertEqual(model.access, .authorized)
    }

    func testPermissionErrorsResetLoadingAndRevocationIsRespected() async {
        let service = FakeCalendarService()
        service.requestError = CalendarError.unavailable
        let model = CalendarViewModel(service: service, observeSystemChanges: false)
        await model.requestAccess()
        XCTAssertFalse(model.isRequestingAccess)
        XCTAssertNotNil(model.errorMessage)
        service.requestError = nil
        await model.requestAccess()
        XCTAssertEqual(model.access, .authorized)
        service.access = .denied
        model.refresh()
        XCTAssertEqual(model.access, .denied)
        XCTAssertTrue(model.events.isEmpty)
        XCTAssertTrue(model.sources.isEmpty)
        await model.requestAccess()
        XCTAssertEqual(service.requests, 2)
    }
}
