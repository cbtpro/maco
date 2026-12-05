import AppKit
import Combine
import EventKit
import Foundation

@MainActor
final class ReminderViewModel: ObservableObject {
    static let shared: ReminderViewModel = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
            return PreviewFixtures.reminders()
        }
        #endif
        return ReminderViewModel()
    }()

    @Published private(set) var enabled: Bool
    @Published private(set) var access: CalendarAccess
    @Published private(set) var lists: [CalendarSource] = []
    @Published private(set) var selectedListIDs: Set<String> = []
    @Published private(set) var dotListIDs: Set<String> = []
    @Published private(set) var reminders: [ReminderEntry] = []
    @Published var errorMessage: String?
    @Published var showCompleted: Bool {
        didSet { defaults.set(showCompleted, forKey: Keys.showCompleted); refresh() }
    }

    private let service: RemindersServing
    private let defaults: UserDefaults
    private var range: DateInterval
    private var generation = 0
    private var subscriptions = Set<AnyCancellable>()
    private enum Keys {
        static let enabled = "calendar_reminders_enabled"
        static let lists = "calendar_reminder_list_ids"
        static let dotLists = "calendar_reminder_dot_ids"
        static let showCompleted = "calendar_reminders_show_completed"
    }

    init(service: RemindersServing? = nil, defaults: UserDefaults = .standard,
         observeSystemChanges: Bool = true, now: Date = Date()) {
        self.service = service ?? EventKitReminderService()
        self.defaults = defaults
        self.enabled = defaults.bool(forKey: Keys.enabled)
        self.access = self.service.access
        self.showCompleted = defaults.bool(forKey: Keys.showCompleted)
        let start = Calendar.current.startOfDay(for: now)
        self.range = DateInterval(start: start, duration: 42 * 86400)
        if observeSystemChanges {
            NotificationCenter.default.publisher(for: .EKEventStoreChanged)
                .merge(with: NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refresh() }
                .store(in: &subscriptions)
        }
    }

    func setEnabled(_ enabled: Bool) async {
        self.enabled = enabled
        defaults.set(enabled, forKey: Keys.enabled)
        if enabled && service.access == .notDetermined {
            do { _ = try await service.requestAccess() }
            catch { errorMessage = error.localizedDescription }
        }
        refresh()
    }

    func setRange(_ range: DateInterval) {
        guard self.range != range else { return }
        self.range = range
        refresh()
    }

    func setList(_ id: String, selected: Bool) {
        if selected { selectedListIDs.insert(id) } else { selectedListIDs.remove(id) }
        defaults.set(Array(selectedListIDs), forKey: Keys.lists)
        refresh()
    }

    func setListDot(_ id: String, visible: Bool) {
        if visible { dotListIDs.insert(id) } else { dotListIDs.remove(id) }
        defaults.set(Array(dotListIDs), forKey: Keys.dotLists)
    }

    func refresh() {
        generation += 1
        let current = generation
        access = service.access
        guard enabled, access == .authorized else {
            lists = []
            selectedListIDs = []
            dotListIDs = []
            reminders = []
            return
        }
        lists = service.lists()
        selectedListIDs = defaults.stringArray(forKey: Keys.lists).map(Set.init) ?? Set(lists.map(\.id))
        dotListIDs = defaults.stringArray(forKey: Keys.dotLists).map(Set.init) ?? Set(lists.map(\.id))
        let ids = selectedListIDs
        let range = self.range
        let showCompleted = self.showCompleted
        Task { [weak self, service] in
            let result = await service.reminders(listIDs: ids, from: range.start, to: range.end, showCompleted: showCompleted)
            guard let self, self.generation == current, self.enabled, service.access == .authorized else { return }
            self.reminders = result
        }
    }

    func reminders(on date: Date, calendar: Calendar) -> [ReminderEntry] {
        reminders.filter { calendar.isDate($0.dueDate, inSameDayAs: date) }
    }

    func dotColors(on date: Date, calendar: Calendar) -> [String] {
        var seen = Set<String>()
        return reminders(on: date, calendar: calendar).compactMap { entry in
            guard dotListIDs.contains(entry.listID), seen.insert(entry.listID).inserted else { return nil }
            return lists.first(where: { $0.id == entry.listID })?.colorHex
        }
    }

    func overdue(now: Date = Date(), calendar: Calendar) -> [ReminderEntry] {
        let today = calendar.startOfDay(for: now)
        return reminders.filter { !$0.isCompleted && !$0.isFutureOccurrence && $0.dueDate < today }
            .sorted { $0.dueDate > $1.dueDate }
    }

    func setCompleted(_ reminder: ReminderEntry, completed: Bool) {
        guard reminder.canWrite && !reminder.isFutureOccurrence else {
            errorMessage = CalendarError.readOnly.localizedDescription
            return
        }
        do {
            try service.setCompleted(reminder, completed: completed)
            refresh()
        } catch {
            errorMessage = error.localizedDescription
            refresh()
        }
    }
}
