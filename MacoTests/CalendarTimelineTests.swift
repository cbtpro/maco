import Foundation
import XCTest
@testable import Maco

final class CalendarTimelineTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return value
    }
    private func date(_ month: Int, _ day: Int, hour: Int = 0, calendar: Calendar? = nil) -> Date {
        (calendar ?? self.calendar).date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }
    private func task(_ id: String, _ start: Date, _ end: Date) -> CalendarTimelineTask {
        CalendarTimelineTask(id: id, title: id, start: start, end: end, colorHex: "007AFF")
    }

    func testCrossWeekTaskSplitsWithContinuationArrowsAndStableLane() throws {
        let value = task("long", date(12, 3), date(12, 12))
        let layout = CalendarTimelineLayout(tasks: [value], start: date(11, 30), dayCount: 42, calendar: calendar, multiDayOnly: true)
        let first = try XCTUnwrap(layout.segments(in: 0..<7).first)
        let second = try XCTUnwrap(layout.segments(in: 7..<14).first)
        XCTAssertEqual(first.startColumn, 3)
        XCTAssertEqual(first.dayCount, 4)
        XCTAssertFalse(first.continuesBefore)
        XCTAssertTrue(first.continuesAfter)
        XCTAssertEqual(second.startColumn, 0)
        XCTAssertEqual(second.dayCount, 5)
        XCTAssertTrue(second.continuesBefore)
        XCTAssertFalse(second.continuesAfter)
        XCTAssertEqual(first.lane, second.lane)
    }

    func testOverlapsUseSeparateLanesAndNonOverlapsReuseLowestAvailableLane() throws {
        let items = [task("a", date(1, 1), date(1, 11)), task("b", date(1, 3), date(1, 6)), task("c", date(1, 6), date(1, 8))]
        let layout = CalendarTimelineLayout(tasks: items.reversed(), start: date(1, 1), dayCount: 14, calendar: calendar)
        XCTAssertEqual(layout.laneCount, 2)
        XCTAssertEqual(layout.placements.map(\.task.id), ["a", "b", "c"])
        XCTAssertEqual(layout.placements.map(\.lane), [0, 1, 1])
    }

    func testMidnightEndIsExclusiveAndSingleDayEventsDoNotBecomeSwimlanes() {
        let single = task("one-day", date(1, 1), date(1, 2))
        let cross = task("overnight", date(1, 1, hour: 23), date(1, 2, hour: 1))
        let layout = CalendarTimelineLayout(tasks: [single, cross], start: date(1, 1), dayCount: 7, calendar: calendar, multiDayOnly: true)
        XCTAssertEqual(layout.placements.count, 1)
        XCTAssertEqual(layout.placements.first?.task.id, "overnight")
        XCTAssertEqual(layout.placements.first?.endColumn, 2)
    }

    func testClipBothEndsAndExcludeEventsEndingAtWindowStart() throws {
        let items = [task("long", date(1, 1), date(2, 1)), task("past", date(1, 1), date(1, 10))]
        let layout = CalendarTimelineLayout(tasks: items, start: date(1, 10), dayCount: 7, calendar: calendar)
        let placement = try XCTUnwrap(layout.placements.first)
        XCTAssertEqual(layout.placements.count, 1)
        XCTAssertEqual(placement.startColumn, 0)
        XCTAssertEqual(placement.endColumn, 7)
        XCTAssertTrue(placement.continuesBefore)
        XCTAssertTrue(placement.continuesAfter)
    }

    func testDSTUsesCivilDaysRatherThanDividingElapsedSeconds() throws {
        var zone = calendar
        zone.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let start = date(3, 7, calendar: zone), end = date(3, 10, calendar: zone)
        XCTAssertEqual(end.timeIntervalSince(start), 71 * 3600)
        let layout = CalendarTimelineLayout(tasks: [task("dst", start, end)], start: start, dayCount: 7, calendar: zone)
        XCTAssertEqual(layout.placements.first?.endColumn, 3)
    }

    func testZeroDurationIsMilestoneAndRepeatingOccurrencesAreNotJoined() {
        let first = task("repeat-1", date(1, 1, hour: 9), date(1, 1, hour: 10))
        let second = task("repeat-2", date(1, 8, hour: 9), date(1, 8, hour: 10))
        let point = task("point", date(1, 2), date(1, 2))
        XCTAssertTrue(point.isMilestone)
        let all = CalendarTimelineLayout(tasks: [first, second, point], start: date(1, 1), dayCount: 14, calendar: calendar)
        XCTAssertEqual(all.placements.count, 3)
        XCTAssertTrue(CalendarTimelineLayout(tasks: [first, second, point], start: date(1, 1), dayCount: 14, calendar: calendar, multiDayOnly: true).placements.isEmpty)
    }

    func testInvalidRangesAndDuplicateOccurrencesDoNotProduceExtraRows() {
        let valid = task("a", date(1, 1), date(1, 5))
        let bad = task("bad", date(1, 5), date(1, 1))
        let layout = CalendarTimelineLayout(tasks: [valid, valid, bad], start: date(1, 1), dayCount: 7, calendar: calendar)
        XCTAssertEqual(layout.placements.count, 1)
        XCTAssertTrue(CalendarTimelineLayout(tasks: [valid], start: date(1, 1), dayCount: 0, calendar: calendar).placements.isEmpty)
    }

    func testGanttWidgetLinkRoutesToItsOwnDestination() {
        let date = date(1, 1)
        let url = CalendarWidgetLink.url(for: date, destination: .gantt)
        XCTAssertEqual(CalendarWidgetLink.date(from: url), date)
        XCTAssertEqual(CalendarWidgetLink.destination(from: url), .gantt)
        XCTAssertEqual(CalendarWidgetLink.destination(from: CalendarWidgetLink.url(for: date)), .calendar)
    }

    func testWidgetRequiresCoverageForTheEntireDisplayedInterval() {
        let snapshot = CalendarWidgetSnapshot(updatedAt: date(1, 1), range: DateInterval(start: date(1, 1), end: date(1, 8)), authorized: true, firstWeekday: 2, showsEventDots: true, events: [])
        XCTAssertTrue(snapshot.covers(DateInterval(start: date(1, 1), end: date(1, 8))))
        XCTAssertFalse(snapshot.covers(DateInterval(start: date(1, 2), end: date(1, 9))))
        XCTAssertFalse(snapshot.covers(DateInterval(start: date(1, 1).addingTimeInterval(-1), end: date(1, 7))))
    }

    func testSnapshotDoesNotExposeUnauthorizedEventOrReminderTasks() {
        let value = task("reminder:private", date(1, 1), date(1, 1))
        var snapshot = CalendarWidgetSnapshot(updatedAt: date(1, 1), range: DateInterval(start: date(1, 1), end: date(2, 1)), authorized: false, firstWeekday: 2, showsEventDots: true, events: [], reminderTasks: [value], remindersAuthorized: false)
        XCTAssertTrue(snapshot.timelineTasks.isEmpty)
        snapshot.remindersAuthorized = true
        XCTAssertEqual(snapshot.timelineTasks.map(\.id), [value.id])
    }
}
