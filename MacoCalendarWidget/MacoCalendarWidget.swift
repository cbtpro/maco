import SwiftUI
import WidgetKit

struct CalendarWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: CalendarWidgetSnapshot?
    var navigation = CalendarWidgetNavigation()
}

struct CalendarWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> CalendarWidgetEntry { Self.sample }

    func getSnapshot(in context: Context, completion: @escaping (CalendarWidgetEntry) -> Void) {
        completion(context.isPreview ? Self.sample : CalendarWidgetEntry(date: Date(), snapshot: CalendarWidgetStore().load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CalendarWidgetEntry>) -> Void) {
        Task {
            let now = Date()
            let navigation = CalendarWidgetNavigation()
            let snapshot = CalendarWidgetStore().load()
            let calendar = CalendarWidgetNavigation.calendar(for: snapshot)
            let years = Set(navigation.visibleDates(at: now, calendar: calendar).map { calendar.component(.year, from: $0) }
                            + [calendar.component(.year, from: now)])
            _ = await CalendarAlmanacUpdater.shared.refresh(years: years, region: snapshot?.decorations?.holidayRegion ?? .mainlandChina)
            completeTimeline(completion: completion)
        }
    }

    private func completeTimeline(completion: @escaping (Timeline<CalendarWidgetEntry>) -> Void) {
        let now = Date()
        let snapshot = CalendarWidgetStore().load()
        let calendar = Calendar.current
        // Include midnight explicitly so the selected day changes even without the app running.
        var dates = [now]
        for hour in 1...24 {
            if let date = calendar.date(byAdding: .hour, value: hour, to: now) { dates.append(date) }
        }
        if let midnight = calendar.nextDate(after: now, matching: DateComponents(hour: 0), matchingPolicy: .nextTime) {
            dates.append(midnight)
        }
        for event in snapshot?.events ?? [] where event.end > now && event.end < now.addingTimeInterval(86400) {
            dates.append(event.end)
        }
        let entries = Set(dates).sorted().map { CalendarWidgetEntry(date: $0, snapshot: snapshot) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(3600))))
    }

    static var sample: CalendarWidgetEntry {
        let now = Date()
        let day = Calendar.current.startOfDay(for: now)
        return CalendarWidgetEntry(date: now, snapshot: CalendarWidgetSnapshot(
            updatedAt: now, range: DateInterval(start: day.addingTimeInterval(-86400 * 40), end: day.addingTimeInterval(86400 * 70)),
            authorized: true, firstWeekday: Calendar.current.firstWeekday, showsEventDots: true,
            events: [CalendarWidgetEvent(id: "multi-day", title: L10n.tr("跨天任务"),
                                         start: Calendar.current.date(byAdding: .day, value: -2, to: day) ?? day,
                                         end: Calendar.current.date(byAdding: .day, value: 4, to: day) ?? now,
                                         isAllDay: true, colorHex: "34A853", showsDot: true, location: nil),
                     CalendarWidgetEvent(id: "sample", title: L10n.tr("项目例会"), start: now.addingTimeInterval(3600),
                                         end: now.addingTimeInterval(7200), isAllDay: false,
                                         colorHex: "007AFF", showsDot: true, location: L10n.tr("会议室"))],
            reminderTasks: [CalendarTimelineTask(id: "deadline", title: L10n.tr("交付提醒"),
                                                start: day.addingTimeInterval(86400 * 5), end: day.addingTimeInterval(86400 * 5),
                                                colorHex: "FF9500", source: .reminder)], remindersAuthorized: true))
    }
}

struct MacoCalendarWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: CalendarWidgetStore.kind, provider: CalendarWidgetProvider()) { entry in
            CalendarWidgetView(entry: entry)
                .containerBackground(MacoPalette.surface, for: .widget).tint(MacoPalette.accent)
        }
        .configurationDisplayName(L10n.tr("Maco 日历"))
        .description(L10n.tr("查看月历、日期标记和未来七天的日程。"))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
