import SwiftUI
import WidgetKit

struct CalendarWidgetView: View {
    let entry: CalendarWidgetEntry
    @Environment(\.widgetFamily) private var family

    private var localization: Localization { Localization(languageIdentifier: entry.snapshot?.languageIdentifier) }
    private var calendar: Calendar { entry.snapshot?.calendar ?? Calendar.current }
    private var hasCurrentData: Bool { entry.snapshot?.covers(entry.date) == true }

    var body: some View {
        Group {
            if family == .systemMedium {
                HStack(alignment: .top, spacing: 16) {
                    month
                    Divider()
                    agenda(limit: 3)
                }
            } else if family == .systemLarge {
                VStack(alignment: .leading, spacing: 12) {
                    month
                    Divider()
                    agenda(limit: 3)
                }
            } else {
                month
            }
        }
        .environment(\.locale, localization.locale)
        .widgetURL(CalendarWidgetLink.url(for: entry.date))
    }

    private var month: some View {
        let grid = CalendarGrid(month: entry.date, calendar: calendar)
        return VStack(spacing: family == .systemLarge ? 4 : 2) {
            HStack {
                Text(entry.date, format: .dateTime.year().month(.wide).locale(localization.locale))
                    .font(.system(size: family == .systemSmall ? 13 : 15, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
            }
            HStack(spacing: 0) {
                ForEach(Array(grid.weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol).font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            ForEach(0..<6, id: \.self) { week in
                HStack(spacing: 0) {
                    ForEach(Array(grid.days.dropFirst(week * 7).prefix(7)), id: \.self) { date in
                        day(date)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(localization.tr("月历"))
    }

    private func day(_ date: Date) -> some View {
        let today = calendar.isDate(date, inSameDayAs: entry.date)
        let thisMonth = calendar.isDate(date, equalTo: entry.date, toGranularity: .month)
        let colors = dotColors(on: date)
        return VStack(spacing: 0) {
            Text("\(calendar.component(.day, from: date))")
                .font(.system(size: family == .systemSmall ? 9 : 10, weight: today ? .bold : .regular, design: .rounded))
                .foregroundStyle(today ? Color.white : (thisMonth ? Color.primary : Color.secondary.opacity(0.45)))
                .frame(width: 17, height: family == .systemSmall ? 11 : 12)
                .background { if today { Capsule().fill(Color.accentColor) } }
            HStack(spacing: 2) {
                ForEach(Array(colors.enumerated()), id: \.offset) { _, hex in
                    Circle().fill(Color(widgetHex: hex)).frame(width: 2, height: 2)
                }
            }
            .frame(height: 2)
        }
        .frame(maxWidth: .infinity)
        .accessibilityLabel(localization.date(date, dateStyle: .complete, timeStyle: .omitted) + (today ? localization.tr("，今天") : ""))
    }

    private func dotColors(on date: Date) -> [String] {
        guard hasCurrentData, let snapshot = entry.snapshot, snapshot.showsEventDots else { return [] }
        var seen = Set<String>()
        return Array(snapshot.events(on: date).filter(\.showsDot).compactMap {
            seen.insert($0.colorHex).inserted ? $0.colorHex : nil
        }.prefix(3))
    }

    private func agenda(limit: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(localization.tr("近期日程")).font(.subheadline.bold())
            if let snapshot = entry.snapshot, hasCurrentData, snapshot.authorized {
                let events = snapshot.upcoming(at: entry.date, limit: limit)
                if events.isEmpty {
                    Text(localization.tr("未来七天暂无日程")).font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(events) { event in
                        HStack(alignment: .top, spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(Color(widgetHex: event.colorHex)).frame(width: 3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(event.title).font(.caption.weight(.medium)).lineLimit(1)
                                    .privacySensitive()
                                Text(eventTime(event)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                if family == .systemLarge, let location = event.location, !location.isEmpty {
                                    Text(location).font(.caption2).foregroundStyle(.secondary).lineLimit(1).privacySensitive()
                                }
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Text(localization.format("同步于 %@", localization.date(snapshot.updatedAt, dateStyle: calendar.isDate(snapshot.updatedAt, inSameDayAs: entry.date) ? .omitted : .numeric, timeStyle: .shortened)))
                    .font(.system(size: 9)).foregroundStyle(.tertiary)
            } else {
                Text(entry.snapshot?.authorized == false ? localization.tr("打开 Maco，授权日历访问") : localization.tr("打开 Maco 同步日历"))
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

private extension Color {
    init(widgetHex: String) {
        let value = UInt64(widgetHex, radix: 16) ?? 0x007AFF
        self.init(red: Double((value >> 16) & 255) / 255,
                  green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}

#if DEBUG
#Preview(as: .systemSmall) { MacoCalendarWidget() } timeline: { CalendarWidgetProvider.sample }
#Preview(as: .systemMedium) { MacoCalendarWidget() } timeline: { CalendarWidgetProvider.sample }
#Preview(as: .systemLarge) { MacoCalendarWidget() } timeline: { CalendarWidgetProvider.sample }
#endif
