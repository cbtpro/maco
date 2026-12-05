import Foundation
import XCTest
@testable import Maco

final class CalendarWidgetNavigationTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        value.firstWeekday = 2
        return value
    }
    private func date(_ year: Int, _ month: Int, _ day: Int, calendar: Calendar? = nil) -> Date {
        (calendar ?? self.calendar).date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    func testUninitializedWidgetUsesSystemWeekStartForBothRenderingAndActions() throws {
        let fallback = CalendarWidgetNavigation.calendar(for: nil)
        let now = date(2026, 12, 5, calendar: fallback)
        let systemStart = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: now)?.start)
        var state = CalendarWidgetNavigation(mode: .week)
        XCTAssertEqual(state.visibleDates(at: now, calendar: fallback).first, systemStart)
        state.apply(.next, now: now, calendar: fallback)
        XCTAssertEqual(state.visibleDates(at: now, calendar: fallback).first, Calendar.current.date(byAdding: .day, value: 7, to: systemStart))
        let override = Calendar.current.firstWeekday % 7 + 1
        let snapshot = CalendarWidgetSnapshot(updatedAt: now, range: DateInterval(start: now, duration: 86400), authorized: false, firstWeekday: override, showsEventDots: true, events: [])
        XCTAssertEqual(CalendarWidgetNavigation.calendar(for: snapshot).firstWeekday, override)
    }

    func testMonthNavigationDoesNotSkipMonthsWhenStartingOnDay31() {
        let now = date(2026, 1, 31)
        var state = CalendarWidgetNavigation()
        state.apply(.next, now: now, calendar: calendar)
        XCTAssertEqual(calendar.component(.month, from: state.displayDate(at: now)), 2)
        state.apply(.next, now: now, calendar: calendar)
        XCTAssertEqual(calendar.component(.month, from: state.displayDate(at: now)), 3)
        state.apply(.previous, now: now, calendar: calendar)
        XCTAssertEqual(calendar.component(.month, from: state.displayDate(at: now)), 2)
    }

    func testTodayResumesFollowingTimeAndPreservesWeekMode() {
        let now = date(2026, 12, 5)
        var state = CalendarWidgetNavigation()
        state.apply(.week, now: now, calendar: calendar)
        state.apply(.previous, now: now, calendar: calendar)
        XCTAssertNotNil(state.anchorDate)
        state.apply(.today, now: now, calendar: calendar)
        XCTAssertNil(state.anchorDate)
        XCTAssertEqual(state.mode, .week)
        let tomorrow = date(2026, 12, 6)
        XCTAssertEqual(state.displayDate(at: tomorrow), tomorrow)
    }

    func testWeekNavigationAndYearBoundaryHonorWeekStart() throws {
        let now = date(2026, 12, 31)
        var state = CalendarWidgetNavigation(mode: .week)
        let days = state.visibleDates(at: now, calendar: calendar)
        XCTAssertEqual(days.count, 7)
        XCTAssertEqual(calendar.component(.weekday, from: try XCTUnwrap(days.first)), 2)
        XCTAssertEqual(calendar.component(.year, from: try XCTUnwrap(days.last)), 2027)
        state.apply(.next, now: now, calendar: calendar)
        XCTAssertEqual(calendar.component(.day, from: state.displayDate(at: now)), 4)
        XCTAssertEqual(calendar.component(.month, from: state.displayDate(at: now)), 1)
    }

    func testMonthGridUsesFourFiveOrSixRowsAndIncludesLeapDay() {
        var sunday = calendar
        sunday.firstWeekday = 1
        XCTAssertEqual(CalendarWidgetNavigation().visibleDates(at: date(2026, 2, 1), calendar: sunday).count, 28)
        XCTAssertEqual(CalendarWidgetNavigation().visibleDates(at: date(2026, 8, 1), calendar: sunday).count, 42)
        let leap = CalendarWidgetNavigation().visibleDates(at: date(2024, 2, 1), calendar: calendar)
        XCTAssertEqual(leap.count, 35)
        XCTAssertTrue(leap.contains { calendar.component(.month, from: $0) == 2 && calendar.component(.day, from: $0) == 29 })
    }

    func testWeekIntervalUsesCivilDaysAcrossDST() throws {
        var zone = calendar
        zone.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let state = CalendarWidgetNavigation(mode: .week)
        let interval = try XCTUnwrap(state.visibleInterval(at: date(2026, 3, 8, calendar: zone), calendar: zone))
        XCTAssertEqual(interval.duration, 167 * 3600)
    }

    func testNavigationIsPersistedAndCorruptStateFallsBackToToday() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CalendarWidgetNavigationStore(containerURL: directory)
        let now = date(2026, 12, 5)
        let first = try store.apply(.previous, now: now, calendar: calendar)
        XCTAssertEqual(CalendarWidgetNavigationStore(containerURL: directory).load(), first)
        let second = try store.apply(.previous, now: now, calendar: calendar)
        XCTAssertEqual(calendar.component(.month, from: second.displayDate(at: now)), 10)
        try Data("invalid".utf8).write(to: XCTUnwrap(store.fileURL))
        XCTAssertEqual(store.load(), CalendarWidgetNavigation())
        XCTAssertThrowsError(try CalendarWidgetNavigationStore(containerURL: nil).apply(.next, calendar: calendar))
    }

    func testBrowsedPageDoesNotLeakIntoTodayGanttAndDistinguishesMissingFromEmpty() throws {
        let now = date(2026, 12, 5), old = date(2026, 10, 5)
        let event = CalendarWidgetEvent(id: "old", title: "Old event", start: old, end: old.addingTimeInterval(3600), isAllDay: false, colorHex: "007AFF", showsDot: true, location: nil)
        let oldRange = DateInterval(start: date(2026, 10, 1), end: date(2026, 11, 1))
        var snapshot = CalendarWidgetSnapshot(updatedAt: now, range: DateInterval(start: date(2026, 12, 1), end: date(2027, 2, 1)), authorized: true, firstWeekday: 2, showsEventDots: true, events: [], browsedPage: CalendarWidgetEventPage(range: oldRange, events: [event]))
        XCTAssertEqual(snapshot.events(on: old).map(\.id), ["old"])
        XCTAssertEqual(snapshot.events(in: oldRange)?.map(\.id), ["old"])
        XCTAssertEqual(snapshot.events(in: DateInterval(start: now, duration: 86400)), [])
        XCTAssertNil(snapshot.events(in: DateInterval(start: date(2026, 9, 1), end: date(2026, 10, 1))))
        XCTAssertTrue(snapshot.timelineTasks.isEmpty)
        snapshot = CalendarWidgetSnapshot(updatedAt: now, range: snapshot.range, authorized: false, firstWeekday: 2, showsEventDots: true, events: [], browsedPage: snapshot.browsedPage)
        XCTAssertTrue(snapshot.events(on: old).isEmpty)
        XCTAssertNil(snapshot.events(in: oldRange))
    }
}
