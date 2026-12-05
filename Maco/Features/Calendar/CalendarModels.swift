import Foundation

enum CalendarAccess: Equatable {
    case notDetermined, authorized, denied, restricted, writeOnly
}

struct CalendarSource: Identifiable, Equatable {
    let id: String
    let title: String
    let source: String
    let colorHex: String
    let canWrite: Bool
}

struct CalendarEntry: Identifiable, Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let calendarID: String
    let calendarTitle: String
    let colorHex: String
    let location: String?
    let notes: String?
    let url: URL?
    let isRecurring: Bool
    let canDelete: Bool
}

enum EventRepeat: String, CaseIterable, Identifiable {
    case none, daily, weekly, biweekly, monthly, yearly
    var id: Self { self }
    var title: String {
        switch self {
        case .none: return "不重复"
        case .daily: return "每天"
        case .weekly: return "每周"
        case .biweekly: return "每两周"
        case .monthly: return "每月"
        case .yearly: return "每年"
        }
    }
}

struct NewCalendarEvent {
    var title: String
    var calendarID: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var location: String
    var notes: String
    var url: String
    var recurrence: EventRepeat
    var recurrenceEnd: Date?
    var alertOffset: TimeInterval?
}

enum CalendarDeleteSpan {
    case occurrence, future
}

enum CalendarError: LocalizedError {
    case unavailable
    case invalidEvent
    case readOnly

    var errorDescription: String? {
        switch self {
        case .unavailable: return "日程已不存在，或日历权限不可用。"
        case .invalidEvent: return "请填写标题，确认结束时间晚于开始时间，并检查网址。"
        case .readOnly: return "所选日历不可修改。"
        }
    }
}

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
