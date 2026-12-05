import Combine
import Foundation

extension CalendarEntry {
    var timelineTask: CalendarTimelineTask {
        CalendarTimelineTask(id: id, title: title, start: start, end: end, colorHex: colorHex)
    }
}

@MainActor
final class CalendarGanttViewModel: ObservableObject {
    @Published var startDate: Date
    @Published var dayCount = 14
    @Published private(set) var events: [CalendarEntry] = []
    @Published private(set) var reminderTasks: [CalendarTimelineTask] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    private let service: CalendarServing
    private let reminderService: RemindersServing
    private var request: Task<Void, Never>?
    private var generation = 0

    init(start: Date = Date(), service: CalendarServing? = nil, reminderService: RemindersServing? = nil) {
        self.startDate = start
        self.service = service ?? EventKitCalendarService()
        self.reminderService = reminderService ?? EventKitReminderService()
    }

    var tasks: [CalendarTimelineTask] { events.map(\.timelineTask) + reminderTasks }

    func refresh(model: CalendarViewModel, reminders: ReminderViewModel) {
        generation += 1
        let current = generation
        request?.cancel()
        let start = model.calendar.startOfDay(for: startDate)
        guard let end = model.calendar.date(byAdding: .day, value: dayCount, to: start) else { return }
        events = model.access == .authorized && service.access == .authorized
            ? service.events(from: start, to: end, calendarIDs: model.selectedCalendarIDs) : []
        reminderTasks = []
        isLoading = false
        guard reminders.enabled, reminders.access == .authorized, reminderService.access == .authorized else { return }
        let ids = reminders.selectedListIDs
        let colors = Dictionary(uniqueKeysWithValues: reminders.lists.map { ($0.id, $0.colorHex) })
        let completed = reminders.showCompleted
        isLoading = true
        request = Task { [weak self, reminderService] in
            let entries = await reminderService.reminders(listIDs: ids, from: start, to: end, showCompleted: completed)
            guard let self, !Task.isCancelled, self.generation == current else { return }
            guard reminders.enabled, reminders.access == .authorized, reminderService.access == .authorized,
                  reminders.selectedListIDs == ids, reminders.showCompleted == completed else { self.isLoading = false; return }
            self.reminderTasks = entries.map {
                CalendarTimelineTask(id: "reminder:" + $0.id, title: $0.title, start: $0.dueDate, end: $0.dueDate,
                                     colorHex: colors[$0.listID] ?? "FF9500", source: .reminder, isCompleted: $0.isCompleted)
            }
            self.isLoading = false
        }
    }

    func delete(_ event: CalendarEntry, span: CalendarDeleteSpan, model: CalendarViewModel, reminders: ReminderViewModel) {
        do {
            try service.delete(event, span: span)
            model.refresh()
            refresh(model: model, reminders: reminders)
        } catch { errorMessage = error.localizedDescription }
    }
}
