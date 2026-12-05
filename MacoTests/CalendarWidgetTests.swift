import Foundation
import XCTest
@testable import Maco

final class CalendarWidgetTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ id: String, start: Date, end: Date, allDay: Bool = false) -> CalendarWidgetEvent {
        CalendarWidgetEvent(id: id, title: id, start: start, end: end, isAllDay: allDay,
                            colorHex: "007AFF", showsDot: true, location: nil)
    }

    private func snapshot(events: [CalendarWidgetEvent], authorized: Bool = true) -> CalendarWidgetSnapshot {
        CalendarWidgetSnapshot(updatedAt: day, range: DateInterval(start: day, duration: 86400 * 70),
                               authorized: authorized, firstWeekday: 2, showsEventDots: true, events: events)
    }

    func testMidnightEndIsExclusiveAndZeroDurationEventsRemainVisible() throws {
        let calendar = snapshot(events: []).calendar
        let start = calendar.startOfDay(for: day)
        let next = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: start))
        let data = snapshot(events: [event("all-day", start: start, end: next, allDay: true),
                                     event("instant", start: next, end: next)])
        XCTAssertEqual(data.events(on: start).map(\.id), ["all-day"])
        XCTAssertEqual(data.events(on: next).map(\.id), ["instant"])
        XCTAssertEqual(data.calendar.firstWeekday, 2)
    }

    func testUpcomingOmitsEndedEventsIncludesOngoingAndRespectsLimit() {
        let data = snapshot(events: [
            event("ended", start: day.addingTimeInterval(-200), end: day),
            event("ongoing", start: day.addingTimeInterval(-100), end: day.addingTimeInterval(100)),
            event("next", start: day.addingTimeInterval(200), end: day.addingTimeInterval(300)),
            event("later", start: day.addingTimeInterval(86400 * 9), end: day.addingTimeInterval(86400 * 9 + 100))
        ])
        XCTAssertEqual(data.upcoming(at: day, limit: 3).map(\.id), ["ongoing", "next"])
        XCTAssertEqual(data.upcoming(at: day, limit: 1).map(\.id), ["ongoing"])
        XCTAssertTrue(data.upcoming(at: day, limit: 0).isEmpty)
        XCTAssertFalse(data.covers(day.addingTimeInterval(86400 * 70)))
    }

    func testUnauthorizedSnapshotDoesNotExposeEvents() {
        let data = snapshot(events: [event("private", start: day, end: day.addingTimeInterval(100))], authorized: false)
        XCTAssertTrue(data.events(on: day).isEmpty)
        XCTAssertTrue(data.upcoming(at: day, limit: 3).isEmpty)
    }

    func testSharedSnapshotRoundTripAndCorruptDataFallback() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CalendarWidgetStore(containerURL: directory)
        XCTAssertNil(store.load())
        let original = snapshot(events: [event("sample", start: day, end: day.addingTimeInterval(100))])
        try store.save(original)
        XCTAssertEqual(store.load(), original)
        try Data("invalid".utf8).write(to: XCTUnwrap(store.fileURL))
        XCTAssertNil(store.load())
        XCTAssertThrowsError(try CalendarWidgetStore(containerURL: nil).save(original))
    }

    func testOldSnapshotWithoutDecorationSettingsRemainsReadable() throws {
        let original = snapshot(events: [])
        let encoded = try JSONEncoder().encode(original)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "decorations")
        object.removeValue(forKey: "languageIdentifier")
        let decoded = try JSONDecoder().decode(CalendarWidgetSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.decorations)
        XCTAssertNil(decoded.languageIdentifier)
        XCTAssertEqual(decoded.events, original.events)
        XCTAssertEqual(decoded.authorized, original.authorized)
    }

    func testWidgetLinkRoundTripAndRejectsInvalidDates() throws {
        XCTAssertEqual(CalendarWidgetLink.date(from: CalendarWidgetLink.url(for: day)), day)
        for value in ["https://calendar?date=123", "maco://other?date=123", "maco://calendar", "maco://calendar?date=nan", "maco://calendar?date=inf", "maco://calendar?date=1e20"] {
            XCTAssertNil(CalendarWidgetLink.date(from: try XCTUnwrap(URL(string: value))))
        }
    }
}

@MainActor
private final class WidgetCalendarService: CalendarServing {
    var access: CalendarAccess = .authorized
    var fetchedRange: DateInterval?
    var fetchedIDs: Set<String> = []
    var items: [CalendarEntry] = []
    func requestAccess() async throws -> Bool { true }
    func calendars() -> [CalendarSource] {
        [CalendarSource(id: "work", title: "工作", source: "本地", colorHex: "007AFF", canWrite: true)]
    }
    func events(from: Date, to: Date, calendarIDs: Set<String>) -> [CalendarEntry] {
        fetchedRange = DateInterval(start: from, end: to)
        fetchedIDs = calendarIDs
        return items.filter { calendarIDs.contains($0.calendarID) }
    }
    func create(_ event: NewCalendarEvent) throws {}
    func delete(_ event: CalendarEntry, span: CalendarDeleteSpan) throws {}
}

@MainActor
final class CalendarWidgetPublisherTests: XCTestCase {
    func testExportsCurrentMonthAndSettingsThenClearsDataWhenPermissionIsRevoked() throws {
        let suite = "MacoWidgetPublisherTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let service = WidgetCalendarService()
        let now = Date()
        service.items = [CalendarEntry(id: "event", title: "会议", start: now, end: now.addingTimeInterval(3600),
                                      isAllDay: false, calendarID: "work", calendarTitle: "工作", colorHex: "007AFF",
                                      location: "会议室", notes: "不共享的备注", url: nil, isRecurring: false, canDelete: true)]
        let model = CalendarViewModel(service: service, defaults: defaults, observeSystemChanges: false)
        model.refresh()
        model.moveMonth(-12)
        model.showLocations = false
        model.decorations.holidayRegion = .hongKong
        let reopenedModel = CalendarViewModel(service: service, defaults: defaults, observeSystemChanges: false)
        XCTAssertEqual(reopenedModel.decorations.holidayRegion, .hongKong)
        model.decorations.showSolarTerms = false
        model.decorations.highlightWeekends = false
        model.setCalendarDot("work", visible: false)
        let store = CalendarWidgetStore(containerURL: directory)
        let publisher = CalendarWidgetPublisher(model: model, service: service, store: store, reload: {})
        publisher.publish(now: now)
        let data = try XCTUnwrap(store.load())
        XCTAssertEqual(service.fetchedRange?.start, CalendarGrid(month: now, calendar: model.calendar).days.first)
        XCTAssertEqual(service.fetchedIDs, ["work"])
        XCTAssertEqual(data.events.count, 1)
        XCTAssertEqual(data.languageIdentifier, L10n.languageIdentifier)
        XCTAssertEqual(data.decorations, model.decorations)
        XCTAssertEqual(data.decorations?.holidayRegion, .hongKong)
        XCTAssertNil(data.events.first?.location)
        XCTAssertEqual(data.events.first?.showsDot, false)
        XCTAssertFalse(try String(contentsOf: XCTUnwrap(store.fileURL), encoding: .utf8).contains("不共享的备注"))
        service.access = .denied
        model.refresh()
        publisher.publish(now: now)
        XCTAssertEqual(store.load()?.authorized, false)
        XCTAssertEqual(store.load()?.events, [])
    }
}
