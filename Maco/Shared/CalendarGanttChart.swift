import SwiftUI

/// One task per row. The app scrolls the date pane while keeping task names visible.
struct CalendarGanttChart: View {
    let tasks: [CalendarTimelineTask]
    let start: Date
    let dayCount: Int
    let calendar: Calendar
    let localization: Localization
    let decorations: CalendarDecorationSettings
    var referenceDate = Date()
    var compact = false
    var onSelect: ((CalendarTimelineTask) -> Void)? = nil

    private var layout: CalendarTimelineLayout { CalendarTimelineLayout(tasks: tasks, start: start, dayCount: dayCount, calendar: calendar) }
    private var rowHeight: CGFloat { compact ? 25 : 44 }
    private var labelWidth: CGFloat { compact ? 90 : 180 }
    private var headerHeight: CGFloat { compact ? 25 : 42 }
    private var dates: [Date] { (0..<dayCount).compactMap { calendar.date(byAdding: .day, value: $0, to: calendar.startOfDay(for: start)) } }

    var body: some View {
        DebugComponentBoundary("CalendarGanttChart") {
            if compact {
                GeometryReader { geometry in
                    content(dayWidth: max(1, (geometry.size.width - labelWidth) / CGFloat(max(1, dayCount))), scrollDates: false)
                }
                .frame(height: headerHeight + CGFloat(layout.placements.count) * rowHeight)
            } else {
                ScrollView(.vertical) {
                    content(dayWidth: 46, scrollDates: true)
                }
            }
        }
    }

    private func content(dayWidth: CGFloat, scrollDates: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                Text(localization.tr("任务")).font(.caption.bold())
                    .frame(width: labelWidth, height: headerHeight, alignment: .leading)
                ForEach(layout.placements) { placement in
                    selectable(placement.task) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(placement.task.title).font(compact ? .system(size: 10) : .callout)
                                .lineLimit(1).strikethrough(placement.task.isCompleted).privacySensitive()
                            if !compact {
                                Text(placement.task.source == .reminder ? localization.tr("到期提醒") : localization.date(placement.task.start))
                                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .padding(.trailing, 8)
                        .frame(width: labelWidth, height: rowHeight, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                }
            }
            if scrollDates {
                ScrollView(.horizontal) { datePane(dayWidth: dayWidth) }
                    .frame(height: headerHeight + CGFloat(layout.placements.count) * rowHeight)
            } else {
                datePane(dayWidth: dayWidth)
            }
        }
    }

    private func datePane(dayWidth: CGFloat) -> some View {
        let metadata = dates.map { CalendarAlmanac.metadata(for: $0, calendar: calendar, region: decorations.holidayRegion) }
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(dates.enumerated()), id: \.offset) { index, date in
                    let metadata = metadata[index]
                    VStack(spacing: 1) {
                        Text(date, format: (compact ? Date.FormatStyle.dateTime.day() : .dateTime.month(.twoDigits).day(.twoDigits)).locale(localization.locale))
                            .font(.system(size: compact ? 9 : 11, weight: .medium))
                            .lineLimit(1).minimumScaleFactor(0.7)
                        if !compact {
                            Text(metadata.subtitle(settings: decorations, localization: localization))
                                .font(.system(size: 8)).lineLimit(1).minimumScaleFactor(0.6)
                        }
                    }
                    .foregroundStyle(metadata.isDayOff(settings: decorations) ? Color.red : .primary)
                    .frame(width: dayWidth, height: headerHeight)
                    .background(calendar.isDate(date, inSameDayAs: referenceDate) ? Color.accentColor.opacity(0.1) : .clear)
                }
            }
            ForEach(layout.placements) { placement in
                selectable(placement.task) {
                    ZStack(alignment: .leading) {
                        HStack(spacing: 0) {
                            ForEach(Array(dates.enumerated()), id: \.offset) { index, date in
                                let off = metadata[index].isDayOff(settings: decorations)
                                Rectangle().fill(off ? Color.red.opacity(0.04) : Color.secondary.opacity(0.025))
                                    .frame(width: dayWidth)
                                    .overlay(alignment: .trailing) { Rectangle().fill(Color.secondary.opacity(0.12)).frame(width: 0.5) }
                            }
                        }
                        let width = CGFloat(placement.endColumn - placement.startColumn) * dayWidth
                        let color = Color.timelineHex(placement.task.colorHex)
                        if placement.task.isMilestone {
                            RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 8, height: 8)
                                .rotationEffect(.degrees(45))
                                .offset(x: CGFloat(placement.startColumn) * dayWidth + dayWidth / 2 - 4)
                        } else {
                            HStack(spacing: 2) {
                                if placement.continuesBefore { Image(systemName: "chevron.left") }
                                Spacer(minLength: 0)
                                if placement.continuesAfter { Image(systemName: "chevron.right") }
                            }
                            .font(.system(size: 8)).foregroundStyle(color)
                            .padding(.horizontal, 3)
                            .frame(width: max(1, width - 4), height: compact ? 12 : 22)
                            .background(color.opacity(placement.task.isCompleted ? 0.1 : 0.25), in: RoundedRectangle(cornerRadius: 4))
                            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(color.opacity(0.6), lineWidth: 1) }
                            .offset(x: CGFloat(placement.startColumn) * dayWidth + 2)
                        }
                    }
                    .frame(width: CGFloat(dayCount) * dayWidth, height: rowHeight)
                    .contentShape(Rectangle())
                }
                .help(placement.task.title + "\n" + localization.date(placement.task.start) + " – " + localization.date(placement.task.end))
            }
        }
    }

    @ViewBuilder
    private func selectable<Content: View>(_ task: CalendarTimelineTask, @ViewBuilder content: () -> Content) -> some View {
        if let onSelect, task.source == .event {
            Button { onSelect(task) } label: { content() }.buttonStyle(.plain)
        } else { content() }
    }
}
