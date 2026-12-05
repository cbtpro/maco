import Foundation

/// Official 1823 public holidays, including published substitute days. Never creates workdays.
enum HongKongHolidayFeed {
    static let url = URL(string: "https://www.1823.gov.hk/common/ical/sc.json")!

    private struct CalendarFeed: Decodable {
        let vcalendar: [HolidayCalendar]
    }
    private struct HolidayCalendar: Decodable {
        let calscale: String
        let vevent: [Event]
    }
    private struct CivilDate: Decodable {
        let value: String
        init(from decoder: Decoder) throws {
            var values = try decoder.unkeyedContainer()
            value = try values.decode(String.self)
            let parameters = try values.decode([String: String].self)
            guard parameters["value"] == "DATE", values.isAtEnd else { throw URLError(.cannotParseResponse) }
        }
        var key: String? {
            guard value.count == 8, value.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return "\(value.prefix(4))-\(value.dropFirst(4).prefix(2))-\(value.suffix(2))"
        }
    }
    private struct Event: Decodable {
        let dtstart: CivilDate
        let dtend: CivilDate
        let summary: String
    }

    static func decode(_ data: Data, now: Date) throws -> [CalendarAlmanacCache.Record] {
        guard data.count <= 256_000 else { throw URLError(.cannotParseResponse) }
        let response = try JSONDecoder().decode(CalendarFeed.self, from: data)
        guard response.vcalendar.count == 1, let calendar = response.vcalendar.first,
              calendar.calscale == "GREGORIAN", !calendar.vevent.isEmpty else { throw URLError(.cannotParseResponse) }
        var years: [Int: [String: HolidayScheduleDay]] = [:]
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(secondsFromGMT: 0)!
        for event in calendar.vevent {
            guard let start = event.dtstart.key, let end = event.dtend.key,
                  let year = Int(start.prefix(4)), let endYear = Int(end.prefix(4)),
                  (1901...2100).contains(year), CalendarAlmanacCache.validDate(start, year: year),
                  CalendarAlmanacCache.validDate(end, year: endYear),
                  years[year]?[start] == nil, !event.summary.isEmpty, event.summary.count <= 40 else {
                throw URLError(.cannotParseResponse)
            }
            let parts = start.split(separator: "-").compactMap { Int($0) }
            guard let date = gregorian.date(from: DateComponents(year: year, month: parts[1], day: parts[2])),
                  let next = gregorian.date(byAdding: .day, value: 1, to: date) else { throw URLError(.cannotParseResponse) }
            let components = gregorian.dateComponents([.year, .month, .day], from: next)
            guard end == String(format: "%04d-%02d-%02d", components.year!, components.month!, components.day!) else {
                throw URLError(.cannotParseResponse)
            }
            years[year, default: [:]][start] = HolidayScheduleDay(kind: .rest, name: event.summary)
        }
        // Reject partial yearly lists; public Sundays are handled by the calendar's weekend display.
        return try years.keys.sorted().map { year in
            let days = years[year]!
            guard (17...30).contains(days.count) else { throw URLError(.cannotParseResponse) }
            let record = CalendarAlmanacCache.Record(year: year, fetchedAt: now, source: url.absoluteString, holidays: days)
            guard record.isValid(for: .hongKongHolidays, year: year) else { throw URLError(.cannotParseResponse) }
            return record
        }
    }
}
