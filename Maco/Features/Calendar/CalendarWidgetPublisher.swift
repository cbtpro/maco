import Combine
import Foundation
import WidgetKit

/// Publishes today's date range independently of the month currently being browsed.
@MainActor
final class CalendarWidgetPublisher: NSObject, ObservableObject {
    private let model: CalendarViewModel
    private let reminders: ReminderViewModel?
    private let service: CalendarServing
    private let reminderService: RemindersServing
    private let store: CalendarWidgetStore
    private let reload: () -> Void
    private var subscriptions = Set<AnyCancellable>()
    private var reminderRequest: Task<Void, Never>?
    private var generation = 0

    init(model: CalendarViewModel? = nil, reminders: ReminderViewModel? = nil,
         service: CalendarServing? = nil, reminderService: RemindersServing? = nil,
         store: CalendarWidgetStore = CalendarWidgetStore(),
         reload: @escaping () -> Void = {
             WidgetCenter.shared.reloadTimelines(ofKind: CalendarWidgetStore.kind)
             WidgetCenter.shared.reloadTimelines(ofKind: CalendarWidgetStore.ganttKind)
         }) {
        let model = model ?? CalendarViewModel.shared
        self.model = model
        self.reminders = reminders
        self.service = service ?? EventKitCalendarService()
        self.reminderService = reminderService ?? EventKitReminderService()
        self.store = store
        self.reload = reload
        super.init()
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        #endif
        var changes = model.objectWillChange.eraseToAnyPublisher()
        if let reminders { changes = changes.merge(with: reminders.objectWillChange).eraseToAnyPublisher() }
        changes.debounce(for: .milliseconds(250), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.publish() }.store(in: &subscriptions)
        Timer.publish(every: 900, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.model.refresh(); self?.reminders?.refresh() }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: CalendarAlmanacUpdater.changed)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reload() }.store(in: &subscriptions)
        model.refresh()
        reminders?.refresh()
        publish()
        // Refresh archived widget views after an app update even when their data is unchanged.
        reload()
    }

    func publish(now: Date = Date()) {
        generation += 1
        let current = generation
        reminderRequest?.cancel()
        let calendar = model.calendar
        let grid = CalendarGrid(month: now, calendar: calendar)
        guard let start = grid.days.first,
              let end = calendar.date(byAdding: .day, value: 70, to: calendar.startOfDay(for: now)) else { return }
        let authorized = service.access == .authorized
        let calendarIDs = model.selectedCalendarIDs
        let dotIDs = model.dotCalendarIDs
        let showsLocations = model.showLocations
        let entries = authorized ? service.events(from: start, to: end, calendarIDs: calendarIDs) : []
        var snapshot = CalendarWidgetSnapshot(
            updatedAt: now, range: DateInterval(start: start, end: end), authorized: authorized,
            firstWeekday: calendar.firstWeekday, showsEventDots: model.showEventDots,
            events: entries.map {
                CalendarWidgetEvent(id: $0.id, title: $0.title, start: $0.start, end: $0.end, isAllDay: $0.isAllDay,
                                    colorHex: $0.colorHex, showsDot: dotIDs.contains($0.calendarID),
                                    location: showsLocations ? $0.location : nil)
            }, languageIdentifier: L10n.languageIdentifier, decorations: model.decorations,
            reminderTasks: [], remindersAuthorized: false)
        guard let reminders, reminders.enabled, reminders.access == .authorized, reminderService.access == .authorized else {
            write(snapshot)
            return
        }
        // Clear revoked calendar data before waiting for an unrelated asynchronous reminder query.
        if !authorized, store.load()?.authorized == true { write(snapshot) }
        let ids = reminders.selectedListIDs
        let colors = Dictionary(uniqueKeysWithValues: reminders.lists.map { ($0.id, $0.colorHex) })
        let completed = reminders.showCompleted
        reminderRequest = Task { [weak self, reminderService] in
            let entries = await reminderService.reminders(listIDs: ids, from: start, to: end, showCompleted: completed)
            guard let self, !Task.isCancelled, self.generation == current else { return }
            guard reminders.enabled, reminders.access == .authorized, reminderService.access == .authorized,
                  self.model.selectedCalendarIDs == calendarIDs, reminders.selectedListIDs == ids,
                  reminders.showCompleted == completed, self.model.dotCalendarIDs == dotIDs,
                  self.model.showLocations == showsLocations, self.model.decorations == snapshot.decorations,
                  self.model.showEventDots == snapshot.showsEventDots,
                  self.model.calendar.firstWeekday == snapshot.firstWeekday,
                  (self.service.access == .authorized) == authorized else {
                self.publish(now: now)
                return
            }
            snapshot.remindersAuthorized = true
            snapshot.reminderTasks = entries.map {
                CalendarTimelineTask(id: "reminder:" + $0.id, title: $0.title, start: $0.dueDate, end: $0.dueDate,
                                     colorHex: colors[$0.listID] ?? "FF9500", source: .reminder, isCompleted: $0.isCompleted)
            }
            self.write(snapshot)
        }
    }

    private func write(_ snapshot: CalendarWidgetSnapshot) {
        if let previous = store.load(), previous.range == snapshot.range,
           previous.authorized == snapshot.authorized, previous.firstWeekday == snapshot.firstWeekday,
           previous.showsEventDots == snapshot.showsEventDots, previous.events == snapshot.events,
           previous.languageIdentifier == snapshot.languageIdentifier, previous.decorations == snapshot.decorations,
           previous.reminderTasks == snapshot.reminderTasks, previous.remindersAuthorized == snapshot.remindersAuthorized,
           previous.browsedPage == snapshot.browsedPage { return }
        do { try store.save(snapshot); reload() }
        catch { NSLog("Calendar widget snapshot could not be saved: %@", error.localizedDescription) }
    }
}
