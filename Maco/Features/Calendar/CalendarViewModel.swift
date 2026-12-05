import AppKit
import Combine
import EventKit
import Foundation

@MainActor
final class CalendarViewModel: ObservableObject {
    static let shared: CalendarViewModel = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
            return PreviewFixtures.calendar()
        }
        #endif
        return CalendarViewModel()
    }()

    @Published private(set) var access: CalendarAccess
    @Published private(set) var sources: [CalendarSource] = []
    @Published private(set) var events: [CalendarEntry] = []
    @Published var selectedDate: Date
    @Published private(set) var displayedMonth: Date
    @Published var errorMessage: String?
    @Published private(set) var isRequestingAccess = false
    @Published var firstWeekday: Int {
        didSet { defaults.set(firstWeekday, forKey: Keys.firstWeekday); refresh() }
    }
    @Published var agendaDays: Int {
        didSet { defaults.set(agendaDays, forKey: Keys.agendaDays); refresh() }
    }
    @Published var showEventDots: Bool {
        didSet { defaults.set(showEventDots, forKey: Keys.showEventDots) }
    }
    @Published var showWeekNumbers: Bool {
        didSet { defaults.set(showWeekNumbers, forKey: Keys.showWeekNumbers) }
    }
    @Published var showLocations: Bool {
        didSet { defaults.set(showLocations, forKey: Keys.showLocations) }
    }
    @Published var showEmptyDays: Bool {
        didSet { defaults.set(showEmptyDays, forKey: Keys.showEmptyDays) }
    }
    @Published var decorations: CalendarDecorationSettings {
        didSet {
            defaults.set(try? JSONEncoder().encode(decorations), forKey: Keys.decorations)
            if decorations.holidayRegion != oldValue.holidayRegion { refresh() }
        }
    }
    @Published private(set) var selectedCalendarIDs: Set<String> = []
    @Published private(set) var dotCalendarIDs: Set<String> = []

    private let service: CalendarServing
    private let updatesAlmanac: Bool
    private let defaults: UserDefaults
    private var subscriptions = Set<AnyCancellable>()
    private enum Keys {
        static let decorations = "calendar_decorations"
        static let calendars = "calendar_selected_ids"
        static let dotCalendars = "calendar_dot_ids"
        static let firstWeekday = "calendar_first_weekday"
        static let agendaDays = "calendar_agenda_days"
        static let showEventDots = "calendar_show_event_dots"
        static let showWeekNumbers = "calendar_show_week_numbers"
        static let showLocations = "calendar_show_locations"
        static let showEmptyDays = "calendar_show_empty_days"
    }

    init(service: CalendarServing? = nil,
         defaults: UserDefaults = .standard, now: Date = Date(),
         observeSystemChanges: Bool = true) {
        #if MACO_TEST_HOST
        self.updatesAlmanac = false
        #else
        self.updatesAlmanac = observeSystemChanges && ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1"
        #endif
        self.service = service ?? EventKitCalendarService()
        self.defaults = defaults
        self.access = self.service.access
        self.selectedDate = now
        self.displayedMonth = now
        self.decorations = defaults.data(forKey: Keys.decorations)
            .flatMap { try? JSONDecoder().decode(CalendarDecorationSettings.self, from: $0) } ?? CalendarDecorationSettings()
        self.firstWeekday = defaults.integer(forKey: Keys.firstWeekday)
        let savedDays = defaults.integer(forKey: Keys.agendaDays)
        self.agendaDays = [1, 3, 7, 14, 31].contains(savedDays) ? savedDays : 7
        self.showEventDots = defaults.object(forKey: Keys.showEventDots) as? Bool ?? true
        self.showWeekNumbers = defaults.bool(forKey: Keys.showWeekNumbers)
        self.showLocations = defaults.object(forKey: Keys.showLocations) as? Bool ?? true
        self.showEmptyDays = defaults.bool(forKey: Keys.showEmptyDays)
        if observeSystemChanges {
            NotificationCenter.default.publisher(for: CalendarAlmanacUpdater.changed)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &subscriptions)
            NotificationCenter.default.publisher(for: .EKEventStoreChanged)
                .merge(with: NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refresh() }
                .store(in: &subscriptions)
        }
    }

    var calendar: Calendar {
        let current = Calendar.current
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = L10n.locale
        calendar.timeZone = current.timeZone
        calendar.firstWeekday = current.firstWeekday
        calendar.minimumDaysInFirstWeek = current.minimumDaysInFirstWeek
        if (1...7).contains(firstWeekday) { calendar.firstWeekday = firstWeekday }
        return calendar
    }

    var grid: CalendarGrid { CalendarGrid(month: displayedMonth, calendar: calendar) }

    var visibleRange: DateInterval? {
        guard let first = grid.days.first, let last = grid.days.last,
              let endOfGrid = calendar.date(byAdding: .day, value: 1, to: last),
              let endOfAgenda = calendar.date(byAdding: .day, value: agendaDays, to: calendar.startOfDay(for: selectedDate)) else {
            return nil
        }
        return DateInterval(start: min(first, calendar.startOfDay(for: selectedDate)), end: max(endOfGrid, endOfAgenda))
    }

    func refresh() {
        if updatesAlmanac {
            let currentYear = calendar.component(.year, from: Date())
            let years = Set(grid.days.map { calendar.component(.year, from: $0) } + [currentYear, currentYear + 1])
            let region = decorations.holidayRegion
            Task {
                if await CalendarAlmanacUpdater.shared.refresh(years: years, region: region) {
                    NotificationCenter.default.post(name: CalendarAlmanacUpdater.changed, object: nil)
                }
            }
        }
        access = service.access
        guard access == .authorized else {
            sources = []
            events = []
            selectedCalendarIDs = []
            dotCalendarIDs = []
            return
        }
        sources = service.calendars()
        if let stored = defaults.stringArray(forKey: Keys.calendars) {
            selectedCalendarIDs = Set(stored)
        } else {
            selectedCalendarIDs = Set(sources.map(\.id))
        }
        dotCalendarIDs = defaults.stringArray(forKey: Keys.dotCalendars).map(Set.init) ?? Set(sources.map(\.id))
        guard let range = visibleRange else {
            events = []
            return
        }
        events = service.events(from: range.start, to: range.end, calendarIDs: selectedCalendarIDs)
    }

    func requestAccess() async {
        guard !isRequestingAccess else { return }
        errorMessage = nil
        let currentAccess = service.access
        if currentAccess == .authorized {
            refresh()
            return
        }
        guard currentAccess == .notDetermined || currentAccess == .writeOnly else {
            refresh()
            errorMessage = L10n.tr("日历访问未获允许，请在系统设置中开启 Maco 的日历权限。")
            return
        }
        isRequestingAccess = true
        defer { isRequestingAccess = false }
        do {
            _ = try await service.requestAccess()
            refresh()
            if access != .authorized {
                errorMessage = access == .notDetermined
                    ? L10n.tr("系统未完成日历授权，请重新打开应用后重试，或在系统设置中检查日历权限。")
                    : L10n.tr("日历访问未获允许，请在系统设置中开启 Maco 的日历权限。")
            }
        } catch {
            errorMessage = error.localizedDescription
            refresh()
        }
    }

    func setCalendar(_ id: String, selected: Bool) {
        if selected { selectedCalendarIDs.insert(id) } else { selectedCalendarIDs.remove(id) }
        defaults.set(Array(selectedCalendarIDs), forKey: Keys.calendars)
        refresh()
    }

    func setCalendarDot(_ id: String, visible: Bool) {
        if visible { dotCalendarIDs.insert(id) } else { dotCalendarIDs.remove(id) }
        defaults.set(Array(dotCalendarIDs), forKey: Keys.dotCalendars)
    }

    func dotColors(on date: Date) -> [String] {
        var seen = Set<String>()
        return events(on: date).compactMap { event in
            guard dotCalendarIDs.contains(event.calendarID), seen.insert(event.calendarID).inserted else { return nil }
            return event.colorHex
        }
    }

    func select(_ date: Date) {
        selectedDate = date
        displayedMonth = date
        refresh()
    }

    func moveMonth(_ offset: Int) {
        guard let next = calendar.date(byAdding: .month, value: offset, to: displayedMonth) else { return }
        select(next)
    }

    func events(on date: Date) -> [CalendarEntry] {
        guard let day = calendar.dateInterval(of: .day, for: date) else { return [] }
        return events.filter {
            $0.start < day.end && ($0.end > day.start || ($0.end == $0.start && $0.start >= day.start))
        }.sorted {
            if $0.isAllDay != $1.isAllDay { return $0.isAllDay }
            return $0.start < $1.start
        }
    }

    func create(_ draft: NewCalendarEvent) -> Bool {
        do {
            try service.create(draft)
            refresh()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func delete(_ event: CalendarEntry, span: CalendarDeleteSpan) {
        do {
            try service.delete(event, span: span)
            refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
