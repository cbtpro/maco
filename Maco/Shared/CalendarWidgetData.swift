import Foundation

struct CalendarWidgetEvent: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let colorHex: String
    let showsDot: Bool
    let location: String?

    var timelineTask: CalendarTimelineTask {
        CalendarTimelineTask(id: id, title: title, start: start, end: end, colorHex: colorHex)
    }

    func overlaps(_ interval: DateInterval) -> Bool {
        start < interval.end && (end > interval.start || (end == start && start >= interval.start))
    }
}

struct CalendarWidgetEventPage: Codable, Equatable {
    let range: DateInterval
    let events: [CalendarWidgetEvent]
}

struct CalendarWidgetSnapshot: Codable, Equatable {
    let updatedAt: Date
    let range: DateInterval
    let authorized: Bool
    let firstWeekday: Int
    let showsEventDots: Bool
    let events: [CalendarWidgetEvent]
    var languageIdentifier: String? = nil
    var decorations: CalendarDecorationSettings? = nil
    var reminderTasks: [CalendarTimelineTask]? = nil
    var remindersAuthorized: Bool? = nil
    var browsedPage: CalendarWidgetEventPage? = nil

    var timelineTasks: [CalendarTimelineTask] {
        (authorized ? events.map(\.timelineTask) : []) + (remindersAuthorized == true ? reminderTasks ?? [] : [])
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Localization(languageIdentifier: languageIdentifier).locale
        calendar.timeZone = Calendar.current.timeZone
        calendar.firstWeekday = (1...7).contains(firstWeekday) ? firstWeekday : Calendar.current.firstWeekday
        return calendar
    }

    func events(on date: Date) -> [CalendarWidgetEvent] {
        guard authorized, let day = calendar.dateInterval(of: .day, for: date) else { return [] }
        var seen = Set<String>()
        return (events + (browsedPage?.events ?? [])).filter { seen.insert($0.id).inserted && $0.overlaps(day) }.sorted {
            if $0.isAllDay != $1.isAllDay { return $0.isAllDay }
            return ($0.start, $0.title) < ($1.start, $1.title)
        }
    }

    /// nil means the requested period has not been synchronized; an empty array means it is known to be empty.
    func events(in interval: DateInterval) -> [CalendarWidgetEvent]? {
        guard authorized else { return nil }
        let records: [CalendarWidgetEvent]
        if covers(interval) { records = events }
        else if let browsedPage, interval.start >= browsedPage.range.start, interval.end <= browsedPage.range.end { records = browsedPage.events }
        else { return nil }
        return records.filter { $0.overlaps(interval) }.sorted { ($0.start, $0.title) < ($1.start, $1.title) }
    }

    func upcoming(at date: Date, limit: Int) -> [CalendarWidgetEvent] {
        guard authorized, let end = calendar.date(byAdding: .day, value: 7, to: calendar.startOfDay(for: date)) else { return [] }
        return Array(events.filter {
            $0.start < end && ($0.end > date || ($0.end == $0.start && $0.start >= date))
        }.sorted { ($0.start, $0.title) < ($1.start, $1.title) }.prefix(max(0, limit)))
    }

    func covers(_ date: Date) -> Bool { date >= range.start && date < range.end }
    func covers(_ interval: DateInterval) -> Bool { interval.start >= range.start && interval.end <= range.end }
}

/// The widget reads only the minimal display data; notes, meeting URLs and attendees stay in the app.
struct CalendarWidgetStore {
    static let kind = "MacoCalendarWidget"
    static let ganttKind = "MacoTaskGanttWidget"
    static let appGroup = Bundle.main.object(forInfoDictionaryKey: "MacoAppGroupIdentifier") as? String ?? ""

    static var sharedContainerURL: URL? {
        guard !appGroup.isEmpty, !appGroup.contains("$(") else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }
    let fileURL: URL?

    init(containerURL: URL? = sharedContainerURL) {
        fileURL = containerURL?.appendingPathComponent("calendar-widget.json")
    }

    func load() -> CalendarWidgetSnapshot? {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(CalendarWidgetSnapshot.self, from: data)
    }

    func save(_ snapshot: CalendarWidgetSnapshot) throws {
        guard let fileURL else { throw CocoaError(.fileNoSuchFile) }
        try JSONEncoder().encode(snapshot).write(to: fileURL, options: .atomic)
    }
}

enum CalendarWidgetLink {
    enum Destination: String { case calendar, gantt }

    static func destination(from url: URL) -> Destination? {
        guard url.scheme == "maco", let host = url.host else { return nil }
        return Destination(rawValue: host)
    }

    static func url(for date: Date, destination: Destination = .calendar) -> URL {
        var components = URLComponents()
        components.scheme = "maco"
        components.host = destination.rawValue
        components.queryItems = [URLQueryItem(name: "date", value: String(date.timeIntervalSince1970))]
        return components.url!
    }

    static func date(from url: URL) -> Date? {
        guard destination(from: url) != nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let value = components.queryItems?.first(where: { $0.name == "date" })?.value,
              let seconds = Double(value), seconds.isFinite,
              seconds >= -62_135_596_800, seconds <= 253_402_214_400 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}
