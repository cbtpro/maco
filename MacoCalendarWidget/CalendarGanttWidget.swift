import SwiftUI
import WidgetKit

@main
struct MacoWidgets: WidgetBundle {
    var body: some Widget {
        MacoCalendarWidget()
        CalendarGanttWidget()
    }
}

struct CalendarGanttWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: CalendarWidgetStore.ganttKind, provider: CalendarWidgetProvider()) { entry in
            CalendarGanttWidgetView(entry: entry).containerBackground(MacoPalette.surface, for: .widget).tint(MacoPalette.accent)
        }
        .configurationDisplayName(L10n.tr("Maco 任务甘特图"))
        .description(L10n.tr("七天任务时间线，跨天日程与提醒事项到期日。"))
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct CalendarGanttWidgetView: View {
    let entry: CalendarWidgetEntry
    @Environment(\.widgetFamily) private var family
    private var localization: Localization { Localization(languageIdentifier: entry.snapshot?.languageIdentifier) }
    private var calendar: Calendar { CalendarWidgetNavigation.calendar(for: entry.snapshot) }
    private var hasCurrentData: Bool {
        let start = calendar.startOfDay(for: entry.date)
        guard let end = calendar.date(byAdding: .day, value: 7, to: start) else { return false }
        return entry.snapshot?.covers(DateInterval(start: start, end: end)) == true
    }
    private var placements: [CalendarTimelinePlacement] {
        CalendarTimelineLayout(tasks: entry.snapshot?.timelineTasks ?? [], start: entry.date, dayCount: 7, calendar: calendar).placements
    }

    var body: some View {
        let maximum = family == .systemLarge ? 9 : 3
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(localization.tr("任务甘特图")).font(.subheadline.bold())
                Spacer(minLength: 0)
                Text(entry.date, format: .dateTime.month().day().locale(localization.locale))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if let snapshot = entry.snapshot, hasCurrentData, snapshot.authorized || snapshot.remindersAuthorized == true {
                if placements.isEmpty {
                    Text(localization.tr("此时间范围内没有任务")).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                } else {
                    CalendarGanttChart(tasks: Array(placements.prefix(maximum).map(\.task)), start: entry.date, dayCount: 7,
                                       calendar: calendar, localization: localization,
                                       decorations: snapshot.decorations ?? CalendarDecorationSettings(), referenceDate: entry.date, compact: true)
                    Spacer(minLength: 0)
                }
                if placements.count > maximum {
                    Text(localization.format("另有 %@ 项，查看甘特图", String(placements.count - maximum)))
                        .font(.system(size: 9)).foregroundStyle(.secondary)
                } else {
                    Text(localization.tr("条带为日程，菱形为到期提醒")).font(.system(size: 9)).foregroundStyle(.secondary)
                }
            } else {
                Text(localization.tr("打开 Maco 同步日历")).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .environment(\.locale, localization.locale)
        .widgetURL(CalendarWidgetLink.url(for: entry.date, destination: .gantt))
    }
}
