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
    var attendees: [CalendarAttendee] = []
    var additionalAttendeeCount: Int = 0

    var meetingURL: URL? {
        MeetingLink.first(in: [location, url?.absoluteString, notes].compactMap { $0 })
    }
}

struct CalendarAttendee: Identifiable, Equatable {
    let id: String
    let name: String
    let status: String
    let isCurrentUser: Bool
}

enum EventRepeat: String, CaseIterable, Identifiable {
    case none, daily, weekly, biweekly, monthly, yearly
    var id: Self { self }
    var title: String {
        switch self {
        case .none: return L10n.tr("不重复")
        case .daily: return L10n.tr("每天")
        case .weekly: return L10n.tr("每周")
        case .biweekly: return L10n.tr("每两周")
        case .monthly: return L10n.tr("每月")
        case .yearly: return L10n.tr("每年")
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
    var alertOffsets: [TimeInterval]
}

struct EventAlertOption: Identifiable {
    let id: Int
    let title: String
    static let none = Int.max

    static func options(allDay: Bool) -> [EventAlertOption] {
        if allDay {
            return [EventAlertOption(id: none, title: L10n.tr("无")),
                    EventAlertOption(id: 32_400, title: L10n.tr("当天 9:00")),
                    EventAlertOption(id: -54_000, title: L10n.tr("提前 1 天 9:00")),
                    EventAlertOption(id: -140_400, title: L10n.tr("提前 2 天 9:00")),
                    EventAlertOption(id: -572_400, title: L10n.tr("提前 1 周 9:00"))]
        }
        return [EventAlertOption(id: none, title: L10n.tr("无")),
                EventAlertOption(id: 0, title: L10n.tr("开始时")),
                EventAlertOption(id: -300, title: L10n.tr("提前 5 分钟")),
                EventAlertOption(id: -600, title: L10n.tr("提前 10 分钟")),
                EventAlertOption(id: -900, title: L10n.tr("提前 15 分钟")),
                EventAlertOption(id: -1800, title: L10n.tr("提前 30 分钟")),
                EventAlertOption(id: -3600, title: L10n.tr("提前 1 小时")),
                EventAlertOption(id: -7200, title: L10n.tr("提前 2 小时")),
                EventAlertOption(id: -86400, title: L10n.tr("提前 1 天")),
                EventAlertOption(id: -172800, title: L10n.tr("提前 2 天"))]
    }

    static func offsets(_ selection: [Int], allDay: Bool) -> [TimeInterval] {
        let allowed = Set(options(allDay: allDay).map(\.id))
        var seen = Set<Int>()
        return selection.prefix(3).compactMap { value in
            guard value != none, allowed.contains(value), seen.insert(value).inserted else { return nil }
            return TimeInterval(value)
        }
    }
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
        case .unavailable: return L10n.tr("日程已不存在，或日历权限不可用。")
        case .invalidEvent: return L10n.tr("请填写标题，确认结束时间晚于开始时间，并检查网址。")
        case .readOnly: return L10n.tr("所选日历不可修改。")
        }
    }
}
