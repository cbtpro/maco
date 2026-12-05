import Foundation

struct CalendarGrid {
    let days: [Date]
    let weekdaySymbols: [String]

    init(month: Date, calendar: Calendar) {
        guard let interval = calendar.dateInterval(of: .month, for: month),
              let startWeek = calendar.dateInterval(of: .weekOfYear, for: interval.start) else {
            days = []
            weekdaySymbols = []
            return
        }
        days = (0..<42).compactMap { calendar.date(byAdding: .day, value: $0, to: startWeek.start) }
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let offset = calendar.firstWeekday - 1
        weekdaySymbols = (0..<7).map { symbols[($0 + offset) % 7] }
    }
}
