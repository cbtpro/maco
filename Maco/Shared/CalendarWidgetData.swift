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

    func overlaps(_ interval: DateInterval) -> Bool {
        start < interval.end && (end > interval.start || (end == start && start >= interval.start))
    }
}

struct CalendarWidgetSnapshot: Codable, Equatable {
    let updatedAt: Date
    let range: DateInterval
    let authorized: Bool
    let firstWeekday: Int
    let showsEventDots: Bool
    let events: [CalendarWidgetEvent]
    var languageIdentifier: String? = nil

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Localization(languageIdentifier: languageIdentifier).locale
        calendar.timeZone = Calendar.current.timeZone
        calendar.firstWeekday = (1...7).contains(firstWeekday) ? firstWeekday : Calendar.current.firstWeekday
        return calendar
    }

    func events(on date: Date) -> [CalendarWidgetEvent] {
        guard authorized, let day = calendar.dateInterval(of: .day, for: date) else { return [] }
        return events.filter { $0.overlaps(day) }.sorted {
            if $0.isAllDay != $1.isAllDay { return $0.isAllDay }
            return ($0.start, $0.title) < ($1.start, $1.title)
        }
    }

    func upcoming(at date: Date, limit: Int) -> [CalendarWidgetEvent] {
        guard authorized, let end = calendar.date(byAdding: .day, value: 7, to: calendar.startOfDay(for: date)) else { return [] }
        return Array(events.filter {
            $0.start < end && ($0.end > date || ($0.end == $0.start && $0.start >= date))
        }.sorted { ($0.start, $0.title) < ($1.start, $1.title) }.prefix(max(0, limit)))
    }

    func covers(_ date: Date) -> Bool { date >= range.start && date < range.end }
}

/// The widget reads only the minimal display data; notes, meeting URLs and attendees stay in the app.
struct CalendarWidgetStore {
    static let kind = "MacoCalendarWidget"
    static let appGroup = "group.com.example.maco"
    let fileURL: URL?

    init(containerURL: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)) {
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
    static func url(for date: Date) -> URL {
        var components = URLComponents()
        components.scheme = "maco"
        components.host = "calendar"
        components.queryItems = [URLQueryItem(name: "date", value: String(date.timeIntervalSince1970))]
        return components.url!
    }

    static func date(from url: URL) -> Date? {
        guard url.scheme == "maco", url.host == "calendar",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let value = components.queryItems?.first(where: { $0.name == "date" })?.value,
              let seconds = Double(value), seconds.isFinite,
              seconds >= -62_135_596_800, seconds <= 253_402_214_400 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}
