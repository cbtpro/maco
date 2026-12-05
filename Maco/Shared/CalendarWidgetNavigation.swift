import Foundation

enum CalendarWidgetNavigationAction: String, Codable, CaseIterable, Sendable {
    case previous, next, today, month, week
}

struct CalendarWidgetNavigation: Codable, Equatable {
    enum Mode: String, Codable { case month, week }
    var mode: Mode = .month
    /// nil follows the current date, including midnight transitions.
    var anchorDate: Date? = nil

    static func calendar(for snapshot: CalendarWidgetSnapshot?) -> Calendar {
        if let snapshot { return snapshot.calendar }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = L10n.locale
        calendar.timeZone = Calendar.current.timeZone
        calendar.firstWeekday = Calendar.current.firstWeekday
        return calendar
    }

    func displayDate(at now: Date) -> Date { anchorDate ?? now }

    mutating func apply(_ action: CalendarWidgetNavigationAction, now: Date, calendar: Calendar) {
        switch action {
        case .today: anchorDate = nil
        case .month: mode = .month
        case .week: mode = .week
        case .previous, .next:
            let component: Calendar.Component = mode == .month ? .month : .weekOfYear
            let current = displayDate(at: now)
            let origin = calendar.dateInterval(of: component, for: current)?.start ?? calendar.startOfDay(for: current)
            if let date = calendar.date(byAdding: component, value: action == .previous ? -1 : 1, to: origin),
               (1...9999).contains(calendar.component(.year, from: date)) { anchorDate = date }
        }
    }

    func visibleDates(at now: Date, calendar: Calendar) -> [Date] {
        let date = displayDate(at: now)
        if mode == .week {
            guard let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start else { return [] }
            return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
        }
        let grid = CalendarGrid(month: date, calendar: calendar)
        guard let start = grid.days.first, let end = calendar.dateInterval(of: .month, for: date)?.end,
              let count = calendar.dateComponents([.day], from: start, to: end).day else { return [] }
        return Array(grid.days.prefix(min(42, ((count + 6) / 7) * 7)))
    }

    func visibleInterval(at now: Date, calendar: Calendar) -> DateInterval? {
        let days = visibleDates(at: now, calendar: calendar)
        guard let first = days.first, let last = days.last,
              let end = calendar.date(byAdding: .day, value: 1, to: last) else { return nil }
        return DateInterval(start: first, end: end)
    }
}

struct CalendarWidgetNavigationStore {
    static var changedNotification: Notification.Name {
        Notification.Name(CalendarWidgetStore.appGroup + ".calendar-widget-navigation-changed")
    }
    let fileURL: URL?

    init(containerURL: URL? = CalendarWidgetStore.sharedContainerURL) {
        fileURL = containerURL?.appendingPathComponent("calendar-widget-navigation.json")
    }

    func load() -> CalendarWidgetNavigation {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let value = try? JSONDecoder().decode(CalendarWidgetNavigation.self, from: data) else { return CalendarWidgetNavigation() }
        if let date = value.anchorDate {
            guard date.timeIntervalSince1970.isFinite,
                  (-62_135_596_800...253_402_214_400).contains(date.timeIntervalSince1970) else { return CalendarWidgetNavigation() }
        }
        return value
    }

    @discardableResult
    func apply(_ action: CalendarWidgetNavigationAction, now: Date = Date(), calendar: Calendar) throws -> CalendarWidgetNavigation {
        guard let fileURL else { throw CocoaError(.fileNoSuchFile) }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var writeError: Error?
        var result = CalendarWidgetNavigation()
        coordinator.coordinate(writingItemAt: fileURL, options: [], error: &coordinationError) { url in
            do {
                result = load()
                result.apply(action, now: now, calendar: calendar)
                try JSONEncoder().encode(result).write(to: url, options: .atomic)
            } catch { writeError = error }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
        return result
    }
}
