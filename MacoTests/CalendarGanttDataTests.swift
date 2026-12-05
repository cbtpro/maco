import Foundation
import XCTest
@testable import Maco

@MainActor
private final class TimelineEventService: CalendarServing {
    var access: CalendarAccess = .authorized
    var ranges: [DateInterval] = []
    var deleted: [String] = []
    var items: [CalendarEntry] = []
    func requestAccess() async throws -> Bool { true }
    func calendars() -> [CalendarSource] { [CalendarSource(id: "work", title: "Work", source: "Test", colorHex: "007AFF", canWrite: true)] }
    func events(from: Date, to: Date, calendarIDs: Set<String>) -> [CalendarEntry] {
        ranges.append(DateInterval(start: from, end: to))
        return items.filter { calendarIDs.contains($0.calendarID) && $0.start < to && $0.end > from }
    }
    func create(_ event: NewCalendarEvent) throws {}
    func delete(_ event: CalendarEntry, span: CalendarDeleteSpan) throws { deleted.append(event.id) }
}

@MainActor
private final class TimelineReminderService: RemindersServing {
    var access: CalendarAccess = .authorized
    var hold = false
    var pending: [CheckedContinuation<[ReminderEntry], Never>] = []
    var ranges: [DateInterval] = []
    func requestAccess() async throws -> Bool { true }
    func lists() -> [CalendarSource] { [CalendarSource(id: "r", title: "Reminders", source: "Test", colorHex: "FF9500", canWrite: true)] }
    func reminders(listIDs: Set<String>, from: Date, to: Date, showCompleted: Bool) async -> [ReminderEntry] {
        ranges.append(DateInterval(start: from, end: to))
        if hold { return await withCheckedContinuation { pending.append($0) } }
        return []
    }
    func setCompleted(_ entry: ReminderEntry, completed: Bool) throws {}
}

@MainActor
final class CalendarGanttDataTests: XCTestCase {
    private func defaults() throws -> (String, UserDefaults) {
        let name = "MacoGanttTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.set(true, forKey: "calendar_reminders_enabled")
        return (name, defaults)
    }
    private func reminder(_ id: String, due: Date) -> ReminderEntry {
        ReminderEntry(id: id, reminderID: id, title: id, dueDate: due, hasTime: false, listID: "r", listTitle: "Reminders",
                      isCompleted: false, isRecurring: false, isFutureOccurrence: false, canWrite: true)
    }
    private func yieldUntil(_ predicate: () -> Bool) async {
        for _ in 0..<100 {
            if predicate() { return }
            await Task.yield()
        }
        XCTAssertTrue(predicate(), "Scheduled task did not reach the expected state")
    }

    func testGanttUsesOwnQueryAndDeletionCacheWithoutChangingMonthSelection() throws {
        let (name, defaults) = try defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let parent = TimelineEventService(), own = TimelineEventService()
        let model = CalendarViewModel(service: parent, defaults: defaults, observeSystemChanges: false)
        model.refresh()
        let selected = model.selectedDate
        let start = model.calendar.startOfDay(for: selected)
        let end = try XCTUnwrap(model.calendar.date(byAdding: .day, value: 3, to: start))
        own.items = [CalendarEntry(id: "project", title: "Project", start: start, end: end, isAllDay: true,
                                   calendarID: "work", calendarTitle: "Work", colorHex: "007AFF", location: nil,
                                   notes: nil, url: nil, isRecurring: false, canDelete: true)]
        let reminders = ReminderViewModel(service: TimelineReminderService(), defaults: defaults, observeSystemChanges: false)
        let timeline = CalendarGanttViewModel(start: start, service: own, reminderService: TimelineReminderService())
        timeline.refresh(model: model, reminders: reminders)
        XCTAssertEqual(parent.ranges.count, 1)
        XCTAssertEqual(own.ranges.count, 1)
        XCTAssertEqual(model.selectedDate, selected)
        XCTAssertEqual(own.ranges.first?.start, start)
        XCTAssertEqual(own.ranges.first?.end, model.calendar.date(byAdding: .day, value: 14, to: start))
        XCTAssertEqual(timeline.events.map(\.id), ["project"])
        timeline.delete(own.items[0], span: .occurrence, model: model, reminders: reminders)
        XCTAssertEqual(own.deleted, ["project"])
        XCTAssertTrue(parent.deleted.isEmpty)
    }

    func testRapidDateNavigationDiscardsLateReminderResults() async throws {
        let (name, defaults) = try defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let model = CalendarViewModel(service: TimelineEventService(), defaults: defaults, observeSystemChanges: false)
        model.refresh()
        let reminders = ReminderViewModel(service: TimelineReminderService(), defaults: defaults, observeSystemChanges: false)
        reminders.refresh()
        let service = TimelineReminderService()
        service.hold = true
        let timeline = CalendarGanttViewModel(service: TimelineEventService(), reminderService: service)
        timeline.refresh(model: model, reminders: reminders)
        await yieldUntil { service.pending.count == 1 }
        timeline.startDate = try XCTUnwrap(model.calendar.date(byAdding: .day, value: 14, to: timeline.startDate))
        timeline.refresh(model: model, reminders: reminders)
        await yieldUntil { service.pending.count == 2 }
        service.pending[1].resume(returning: [reminder("new", due: timeline.startDate)])
        await yieldUntil { !timeline.isLoading }
        service.pending[0].resume(returning: [reminder("old", due: Date())])
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(timeline.reminderTasks.map(\.title), ["new"])
        XCTAssertTrue(timeline.reminderTasks[0].isMilestone)
    }

    func testWidgetPublisherIgnoresLegacyNavigationAndKeepsCurrentData() throws {
        let (name, defaults) = try defaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: directory) }
        let events = TimelineEventService()
        let model = CalendarViewModel(service: events, defaults: defaults, observeSystemChanges: false)
        model.refresh()
        let now = try XCTUnwrap(model.calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 12)))
        let old = try XCTUnwrap(model.calendar.date(byAdding: .month, value: -1, to: now))
        func event(_ id: String, _ start: Date) -> CalendarEntry {
            CalendarEntry(id: id, title: id, start: start, end: start.addingTimeInterval(3600), isAllDay: false,
                          calendarID: "work", calendarTitle: "Work", colorHex: "007AFF", location: nil,
                          notes: nil, url: nil, isRecurring: false, canDelete: true)
        }
        events.items = [event("today", now), event("previous-month", old)]
        let store = CalendarWidgetStore(containerURL: directory)
        let navigation = CalendarWidgetNavigationStore(containerURL: directory)
        try navigation.apply(.previous, now: now, calendar: model.calendar)
        let publisher = CalendarWidgetPublisher(model: model, service: events, store: store, reload: {})
        publisher.publish(now: now)
        let snapshot = try XCTUnwrap(store.load())
        XCTAssertNil(snapshot.browsedPage)
        XCTAssertEqual(snapshot.timelineTasks.map(\.id), ["today"])
        XCTAssertTrue(snapshot.events(on: old).isEmpty)
        XCTAssertEqual(snapshot.events(on: now).map(\.id), ["today"])
        XCTAssertFalse(snapshot.events.contains(where: { $0.id == "previous-month" }))
        events.access = .denied
        model.refresh()
        publisher.publish(now: now)
        XCTAssertNil(store.load()?.browsedPage)
        XCTAssertTrue(try XCTUnwrap(store.load()?.events).isEmpty)
    }

    func testWidgetPublisherExportsReminderAsADueDateMilestone() async throws {
        let (name, defaults) = try defaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: directory) }
        let events = TimelineEventService()
        let model = CalendarViewModel(service: events, defaults: defaults, observeSystemChanges: false)
        model.refresh()
        let reminders = ReminderViewModel(service: TimelineReminderService(), defaults: defaults, observeSystemChanges: false)
        reminders.refresh()
        let service = TimelineReminderService()
        service.hold = true
        let store = CalendarWidgetStore(containerURL: directory)
        let publisher = CalendarWidgetPublisher(model: model, reminders: reminders, service: events, reminderService: service, store: store, reload: {})
        publisher.publish()
        await yieldUntil { service.pending.count == 1 }
        let due = Date()
        service.pending[0].resume(returning: [reminder("deadline", due: due)])
        await yieldUntil { store.load()?.remindersAuthorized == true }
        let task = try XCTUnwrap(store.load()?.timelineTasks.first)
        XCTAssertEqual(task.source, .reminder)
        XCTAssertTrue(task.isMilestone)
        XCTAssertEqual(task.start, due)
        XCTAssertEqual(task.end, due)
    }

    func testCalendarRevocationClearsCachedEventsBeforeReminderQueryReturns() async throws {
        let (name, defaults) = try defaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: directory) }
        let events = TimelineEventService()
        let model = CalendarViewModel(service: events, defaults: defaults, observeSystemChanges: false)
        model.refresh()
        let reminders = ReminderViewModel(service: TimelineReminderService(), defaults: defaults, observeSystemChanges: false)
        reminders.refresh()
        let service = TimelineReminderService()
        service.hold = true
        let store = CalendarWidgetStore(containerURL: directory)
        let now = Date()
        try store.save(CalendarWidgetSnapshot(updatedAt: now, range: DateInterval(start: now, duration: 86400), authorized: true,
                                              firstWeekday: 2, showsEventDots: true,
                                              events: [CalendarWidgetEvent(id: "private", title: "Private", start: now, end: now.addingTimeInterval(60), isAllDay: false, colorHex: "007AFF", showsDot: true, location: nil)]))
        events.access = .denied
        model.refresh()
        let publisher = CalendarWidgetPublisher(model: model, reminders: reminders, service: events, reminderService: service, store: store, reload: {})
        publisher.publish()
        XCTAssertEqual(store.load()?.authorized, false)
        XCTAssertEqual(store.load()?.events, [])
        await yieldUntil { service.pending.count == 1 }
        service.pending[0].resume(returning: [])
        await yieldUntil { store.load()?.remindersAuthorized == true }
        XCTAssertEqual(store.load()?.events, [])
    }

    func testWidgetPublisherCancelsPendingRemindersWhenDisabled() async throws {
        let (name, defaults) = try defaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: directory) }
        let events = TimelineEventService()
        let model = CalendarViewModel(service: events, defaults: defaults, observeSystemChanges: false)
        model.refresh()
        let reminders = ReminderViewModel(service: TimelineReminderService(), defaults: defaults, observeSystemChanges: false)
        reminders.refresh()
        let service = TimelineReminderService()
        service.hold = true
        let store = CalendarWidgetStore(containerURL: directory)
        let publisher = CalendarWidgetPublisher(model: model, reminders: reminders, service: events, reminderService: service, store: store, reload: {})
        publisher.publish()
        await yieldUntil { service.pending.count == 1 }
        await reminders.setEnabled(false)
        publisher.publish()
        service.pending[0].resume(returning: [reminder("stale", due: Date())])
        for _ in 0..<10 { await Task.yield() }
        let snapshot = try XCTUnwrap(store.load())
        XCTAssertEqual(snapshot.remindersAuthorized, false)
        XCTAssertEqual(snapshot.reminderTasks, [])
        XCTAssertTrue(snapshot.timelineTasks.isEmpty)
    }
}
