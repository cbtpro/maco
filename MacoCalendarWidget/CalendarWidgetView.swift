import SwiftUI
import WidgetKit

struct CalendarWidgetView: View {
    let entry: CalendarWidgetEntry
    @Environment(\.widgetFamily) private var family

    private var localization: Localization { Localization(languageIdentifier: entry.snapshot?.languageIdentifier) }
    private var decorations: CalendarDecorationSettings { entry.snapshot?.decorations ?? CalendarDecorationSettings() }
    private var calendar: Calendar { CalendarWidgetNavigation.calendar(for: entry.snapshot) }
    private var displayDate: Date { entry.date }
    private var dates: [Date] { CalendarWidgetNavigation().visibleDates(at: entry.date, calendar: calendar) }
    private var agendaInterval: DateInterval? {
        guard let end = calendar.date(byAdding: .day, value: 7, to: calendar.startOfDay(for: entry.date)) else { return nil }
        return DateInterval(start: entry.date, end: end)
    }

    var body: some View {
        Group {
            if family == .systemMedium {
                HStack(alignment: .top, spacing: 12) {
                    calendarSection
                    Divider()
                    agenda(limit: 3)
                }
            } else if family == .systemLarge {
                VStack(alignment: .leading, spacing: 10) {
                    calendarSection
                    Divider()
                    agenda(limit: 2)
                }
            } else { calendarSection }
        }
        .environment(\.locale, localization.locale)
        .widgetURL(CalendarWidgetLink.url(for: displayDate))
    }

    private var calendarSection: some View {
        VStack(spacing: 4) {
            Text(displayDate, format: .dateTime.year().month(.wide).locale(localization.locale))
                .font(.system(size: family == .systemLarge ? 14 : 12, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity)
            monthRows
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(localization.tr("月历"))
    }

    private var monthRows: some View {
        let rows = dates.count / 7
        let symbols = CalendarGrid(month: displayDate, calendar: calendar).weekdaySymbols
        return VStack(spacing: 1) {
            HStack(spacing: 0) {
                ForEach(Array(symbols.enumerated()), id: \.offset) { index, symbol in
                    Text(symbol).font(.system(size: 8, weight: .medium))
                        .foregroundStyle(decorations.highlightWeekends && [1, 7].contains((calendar.firstWeekday - 1 + index) % 7 + 1) ? Color.red : .secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            ForEach(0..<rows, id: \.self) { week in
                HStack(spacing: 0) {
                    ForEach(Array(dates.dropFirst(week * 7).prefix(7)), id: \.self) { date in day(date, rowCount: rows) }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private func day(_ date: Date, rowCount: Int) -> some View {
        let size: CalendarDateCell.Size = family == .systemLarge || rowCount == 4 ? .widgetLarge : .widgetCompact
        return CalendarDateCell(date: date, calendar: calendar,
                                metadata: CalendarAlmanac.metadata(for: date, calendar: calendar, region: decorations.holidayRegion), settings: decorations,
                                localization: localization, size: size, isToday: calendar.isDate(date, inSameDayAs: entry.date),
                                isSelected: false, isInMonth: calendar.isDate(date, equalTo: displayDate, toGranularity: .month),
                                dotColors: dotColors(on: date).map { Color.timelineHex($0) })
    }

    private func dotColors(on date: Date) -> [String] {
        guard let snapshot = entry.snapshot, snapshot.showsEventDots else { return [] }
        var seen = Set<String>()
        return Array(snapshot.events(on: date).filter(\.showsDot).compactMap { seen.insert($0.colorHex).inserted ? $0.colorHex : nil }.prefix(3))
    }

    private func agenda(limit: Int) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(localization.tr("近期日程"))
                .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
            if let snapshot = entry.snapshot, let interval = agendaInterval, let records = snapshot.events(in: interval) {
                if records.isEmpty { Text(localization.tr("所选范围内暂无日程")).font(.caption).foregroundStyle(.secondary) }
                ForEach(Array(records.prefix(limit))) { event in
                    HStack(alignment: .top, spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(Color.timelineHex(event.colorHex)).frame(width: 3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.title).font(.caption.weight(.medium)).lineLimit(1).privacySensitive()
                            Text(eventTime(event)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                            if family == .systemLarge, let location = event.location, !location.isEmpty {
                                Text(location).font(.caption2).foregroundStyle(.secondary).lineLimit(1).privacySensitive()
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Text(localization.format("同步于 %@", localization.date(snapshot.updatedAt, dateStyle: calendar.isDate(snapshot.updatedAt, inSameDayAs: entry.date) ? .omitted : .numeric, timeStyle: .shortened)))
                    .font(.system(size: 9)).foregroundStyle(.tertiary).lineLimit(1)
            } else {
                Text(localization.tr(entry.snapshot?.authorized == false ? "打开 Maco，授权日历访问" : "打开 Maco 同步此范围日程"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func eventTime(_ event: CalendarWidgetEvent) -> String {
        let day = calendar.isDate(event.start, inSameDayAs: entry.date) ? localization.tr("今天") : event.start.formatted(.dateTime.month().day().locale(localization.locale))
        return day + " · " + (event.isAllDay ? localization.tr("全天") : localization.date(event.start, dateStyle: .omitted))
    }
}

#if DEBUG
#Preview(as: .systemSmall) { MacoCalendarWidget() } timeline: { CalendarWidgetProvider.sample }
#Preview(as: .systemMedium) { MacoCalendarWidget() } timeline: { CalendarWidgetProvider.sample }
#Preview(as: .systemLarge) { MacoCalendarWidget() } timeline: { CalendarWidgetProvider.sample }
#endif
