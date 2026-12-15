import AppKit
import SwiftUI

struct CalendarPanelView: View {
    @ObservedObject private var model: CalendarViewModel
    @ObservedObject private var reminders: ReminderViewModel
    @Environment(\.openWindow) private var openWindow
    private let compact: Bool
    private let onOpenGantt: (() -> Void)?
    @State private var panelHeight: CGFloat = 570
    @State private var showingGantt = false
    @State private var showingSettings = false
    @State private var showingNewEvent = false
    @State private var selectedEvent: CalendarEntry?
    @State private var recurringReminder: ReminderEntry?

    init(model: CalendarViewModel? = nil, reminders: ReminderViewModel? = nil, compact: Bool = false, onOpenGantt: (() -> Void)? = nil) {
        self.compact = compact
        self.onOpenGantt = onOpenGantt
        self.model = model ?? CalendarViewModel.shared
        self.reminders = reminders ?? ReminderViewModel.shared
    }

    var body: some View {
        DebugComponentBoundary("CalendarPanelView") {
            GeometryReader { geometry in
                if compact {
                    VStack(spacing: 12) {
                        header; weekdayHeader; monthGrid; selectedDayDetails; Divider(); agenda
                    }.padding(16)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            MacoPageHeader("日历与计划", subtitle: "日程、跨天泳道与节假日，在同一个月视图里。")
                            if geometry.size.width >= 880 {
                                HStack(alignment: .top, spacing: 20) {
                                    monthSurface.frame(maxWidth: .infinity)
                                    daySurface.frame(width: 280)
                                }
                            } else {
                                monthSurface
                                daySurface
                            }
                        }.padding(24)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background {
                GeometryReader { geometry in
                    Color.clear.onAppear { panelHeight = geometry.size.height }
                        .onChange(of: geometry.size.height) { panelHeight = $0 }
                }
            }
            .onAppear { model.refresh(); updateReminderRange(); reminders.refresh() }
            .onChange(of: model.selectedDate) { _ in updateReminderRange() }
            .onChange(of: model.firstWeekday) { _ in updateReminderRange() }
            .onChange(of: model.agendaDays) { _ in updateReminderRange() }
            .sheet(isPresented: $showingGantt) {
                VStack {
                    CalendarGanttView(model: model, reminders: reminders, onOpenCalendar: { showingGantt = false })
                    Button(L10n.tr("完成")) { showingGantt = false }.padding(.bottom, 12)
                }.frame(width: 900, height: 600)
            }
            .sheet(isPresented: $showingSettings) { CalendarSettingsView(model: model, reminders: reminders) }
            .sheet(isPresented: $showingNewEvent) { NewCalendarEventView(model: model) }
            .sheet(item: $selectedEvent) { event in
                CalendarEventDetailView(event: event) { span in
                    model.delete(event, span: span)
                }
            }
            .alert(L10n.tr("日历操作失败"), isPresented: Binding(
                get: { model.errorMessage != nil || (!showingSettings && reminders.errorMessage != nil) },
                set: { if !$0 { model.errorMessage = nil; reminders.errorMessage = nil } }
            )) {
                Button(L10n.tr("好")) { model.errorMessage = nil; reminders.errorMessage = nil }
            } message: {
                Text(model.errorMessage ?? reminders.errorMessage ?? "")
            }
            .confirmationDialog(L10n.tr("完成重复提醒？"), isPresented: Binding(
                get: { recurringReminder != nil }, set: { if !$0 { recurringReminder = nil } }
            ), titleVisibility: .visible) {
                if let reminder = recurringReminder {
                    Button(L10n.tr("标记完成")) { reminders.setCompleted(reminder, completed: true); recurringReminder = nil }
                }
                Button(L10n.tr("取消"), role: .cancel) { recurringReminder = nil }
            } message: {
                Text(L10n.tr("系统可能推进到下一次重复提醒，此操作无法在 Maco 中撤销。"))
            }
        }
    }

    private var monthSurface: some View {
        VStack(spacing: 18) { header; weekdayHeader; monthGrid }.macoCard()
    }
    private var daySurface: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(model.selectedDate, format: .dateTime.month().day().locale(L10n.locale))
                .font(.title2.weight(.medium))
            selectedDayDetails
            Divider()
            agenda.frame(minHeight: 250, idealHeight: 430)
        }.macoCard()
    }

    private func updateReminderRange() {
        if let range = model.visibleRange { reminders.setRange(range) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(model.displayedMonth, format: .dateTime.year().month(.wide).locale(L10n.locale))
                .font(compact ? .headline : .title2.weight(.medium))
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: compact ? 112 : 185, alignment: .leading)
            HStack(spacing: 4) {
                Button { model.moveMonth(-1) } label: {
                    Image(systemName: "chevron.left").frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .accessibilityLabel(L10n.tr("上个月"))
                .help(L10n.tr("上个月"))
                Button { model.moveMonth(1) } label: {
                    Image(systemName: "chevron.right").frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .accessibilityLabel(L10n.tr("下个月"))
                .help(L10n.tr("下个月"))
            }
            Button(L10n.tr("今天")) { model.select(Date()) }
            Spacer(minLength: 0)
            Button { openGantt() } label: { Image(systemName: "chart.bar.xaxis") }
                .help(L10n.tr("任务甘特图"))
            Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                .help(L10n.tr("日历设置"))
        }
        .buttonStyle(.borderless)
    }

    private var weekdayHeader: some View {
        HStack(spacing: 0) {
            if model.showWeekNumbers {
                Text(L10n.tr("周")).frame(width: 26)
            }
            ForEach(Array(model.grid.weekdaySymbols.enumerated()), id: \.offset) { index, symbol in
                Text(symbol).frame(maxWidth: .infinity)
                    .foregroundStyle(model.decorations.highlightWeekends && [1, 7].contains((model.calendar.firstWeekday - 1 + index) % 7 + 1) ? Color.red : .secondary)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var monthGrid: some View {
        let days = model.grid.days
        let layout = CalendarTimelineLayout(tasks: model.events.map(\.timelineTask), start: days.first ?? model.displayedMonth,
                                            dayCount: days.count, calendar: model.calendar, multiDayOnly: true)
        let maximumLanes = compact ? 1 : 2
        let height = (0..<6).reduce(CGFloat(0)) { total, week in
            let segments = layout.segments(in: (week * 7)..<(week * 7 + 7))
            let lanes = Set(segments.map(\.lane)).count
            return total + (compact ? 45 : 85) + CGFloat(min(lanes, maximumLanes)) * 15 + (lanes > maximumLanes ? 12 : 0)
        }
        return ScrollView(.vertical) {
            VStack(spacing: 2) {
            ForEach(0..<6, id: \.self) { week in
                VStack(spacing: 1) {
                    HStack(spacing: 0) {
                        if model.showWeekNumbers, days.count == 42 {
                            Text("\(model.calendar.component(.weekOfYear, from: days[week * 7]))")
                                .font(.caption2).foregroundStyle(.secondary).frame(width: 26)
                        }
                        ForEach(Array(days.dropFirst(week * 7).prefix(7)), id: \.self) { day in dayButton(day) }
                    }
                    let segments = layout.segments(in: (week * 7)..<(week * 7 + 7))
                    if !segments.isEmpty {
                        CalendarLaneStrip(segments: segments, maximumLanes: compact ? 1 : 2, localization: L10n.current,
                                          onSelect: { task in selectedEvent = model.events.first { $0.id == task.id } },
                                          onOverflow: {
                                              if let day = days.dropFirst(week * 7).first { model.select(day) }
                                              openGantt()
                                          })
                            .padding(.leading, model.showWeekNumbers ? 26 : 0)
                    }
                }
            }
            }
        }
        .frame(height: min(height, min(compact ? 300 : 640, max(180, panelHeight - (compact ? 230 : 240)))))
    }

    private func openGantt() {
        if let onOpenGantt {
            onOpenGantt()
            openWindow(id: "main")
            NSApplication.shared.activate(ignoringOtherApps: true)
        } else { showingGantt = true }
    }

    private func dayButton(_ day: Date) -> some View {
        let selected = model.calendar.isDate(day, inSameDayAs: model.selectedDate)
        let thisMonth = model.calendar.isDate(day, equalTo: model.displayedMonth, toGranularity: .month)
        let colors = Array((model.dotColors(on: day) + reminders.dotColors(on: day, calendar: model.calendar)).prefix(3))
        return Button {
            model.select(day)
        } label: {
            CalendarDateCell(date: day, calendar: model.calendar,
                             metadata: CalendarAlmanac.metadata(for: day, calendar: model.calendar, region: model.decorations.holidayRegion),
                             settings: model.decorations, localization: L10n.current, size: .app,
                             isToday: model.calendar.isDateInToday(day), isSelected: selected, isInMonth: thisMonth,
                             dotColors: model.showEventDots ? colors.map { Color(hex: $0) } : [], spacious: !compact)
        }
        .buttonStyle(.plain)
        .help(CalendarAlmanac.metadata(for: day, calendar: model.calendar, region: model.decorations.holidayRegion).details(settings: model.decorations, localization: L10n.current))
    }

    private var selectedDayDetails: some View {
        let metadata = CalendarAlmanac.metadata(for: model.selectedDate, calendar: model.calendar, region: model.decorations.holidayRegion)
        let details = metadata.details(settings: model.decorations, localization: L10n.current)
        return VStack(alignment: .leading, spacing: 2) {
            if !details.isEmpty {
                Text(details).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if model.decorations.showHolidays, !CalendarAlmanac.holidayYears(for: model.decorations.holidayRegion).contains(model.calendar.component(.year, from: model.selectedDate)) {
                Text(L10n.tr("当年假期安排未收录")).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var agenda: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.tr("日程")).font(.headline)
                Spacer()
                if model.access == .authorized {
                    Button { showingNewEvent = true } label: {
                        Label(L10n.tr("新建日程"), systemImage: "plus")
                    }
                    .disabled(!model.sources.contains(where: \.canWrite))
                }
            }
            if model.access != .authorized { accessView }
            if model.access == .authorized || (reminders.enabled && reminders.access == .authorized) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        let overdue = reminders.overdue(calendar: model.calendar)
                        if !overdue.isEmpty {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(L10n.tr("已逾期")).font(.caption.bold()).foregroundStyle(.secondary)
                                ForEach(overdue) { reminder in reminderRow(reminder, showDate: true) }
                            }
                        }
                        ForEach(0..<model.agendaDays, id: \.self) { offset in
                            if let day = model.calendar.date(byAdding: .day, value: offset, to: model.calendar.startOfDay(for: model.selectedDate)) {
                                agendaDay(day)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var accessView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.tr("授权后可查看和管理系统日历中的日程。"))
                .foregroundStyle(.secondary)
            if model.access == .notDetermined || model.access == .writeOnly {
                CalendarAuthorizationButton(model: model)
            } else {
                Text(L10n.tr("日历访问受限或已被拒绝。"))
                    .foregroundStyle(.secondary)
                Button(L10n.tr("打开系统设置")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func agendaDay(_ day: Date) -> some View {
        let items = model.events(on: day)
        let dayReminders = reminders.reminders(on: day, calendar: model.calendar)
        if !items.isEmpty || !dayReminders.isEmpty || model.showEmptyDays || model.calendar.isDate(day, inSameDayAs: model.selectedDate) {
            VStack(alignment: .leading, spacing: 5) {
                Text(day, format: .dateTime.month().day().weekday(.wide))
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                if items.isEmpty && dayReminders.isEmpty {
                    Text(L10n.tr("没有日程")).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(items) { event in
                    HStack(alignment: .top, spacing: 8) {
                        Button { selectedEvent = event } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Circle().fill(Color(hex: event.colorHex)).frame(width: 7, height: 7).padding(.top, 5)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(event.title).lineLimit(2)
                                    if model.showLocations, let location = event.location, !location.isEmpty {
                                        Text(location).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                Text(event.isAllDay ? L10n.tr("全天") : L10n.date(event.start, dateStyle: .omitted))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(eventTooltip(event))
                        if let url = event.meetingURL {
                            Button { MeetingLink.open(url) } label: {
                                Image(systemName: "video")
                            }
                            .buttonStyle(.borderless)
                            .help(L10n.tr("加入会议"))
                        }
                    }
                    .contextMenu {
                        if let url = event.meetingURL, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                            Button(L10n.tr("复制会议链接")) {
                                MeetingLink.copy(url)
                            }
                        }
                    }
                }
                ForEach(dayReminders) { reminder in reminderRow(reminder, showDate: false) }
            }
        }
    }

    private func eventTooltip(_ event: CalendarEntry) -> String {
        var lines = [event.title, event.calendarTitle]
        if let location = event.location, !location.isEmpty { lines.append(location) }
        return lines.joined(separator: "\n")
    }

    private func reminderRow(_ reminder: ReminderEntry, showDate: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Toggle("", isOn: Binding(
                get: { reminder.isCompleted },
                set: { completed in
                    if completed && reminder.isRecurring {
                        recurringReminder = reminder
                    } else {
                        reminders.setCompleted(reminder, completed: completed)
                    }
                }
            ))
            .labelsHidden()
            .disabled(!reminder.canWrite || reminder.isFutureOccurrence)
            .accessibilityLabel(L10n.format("完成提醒：%@", reminder.title))
            Text(reminder.title)
                .strikethrough(reminder.isCompleted)
                .opacity(reminder.isFutureOccurrence ? 0.55 : 1)
            Spacer()
            if showDate {
                Text(reminder.dueDate, format: .dateTime.month().day())
                    .font(.caption).foregroundStyle(.secondary)
            } else if reminder.hasTime {
                Text(reminder.dueDate, format: .dateTime.hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private extension Color {
    init(hex: String) {
        let value = UInt64(hex, radix: 16) ?? 0x007AFF
        self.init(red: Double((value >> 16) & 0xff) / 255,
                  green: Double((value >> 8) & 0xff) / 255,
                  blue: Double(value & 0xff) / 255)
    }
}

#if DEBUG
@available(macOS 14.0, *)
#Preview("日历 · 示例日程") {
    CalendarPanelView(model: PreviewFixtures.calendar(), reminders: PreviewFixtures.reminders())
        .frame(width: 350, height: 570)
}

@available(macOS 14.0, *)
#Preview("日历 · 未授权") {
    CalendarPanelView(model: PreviewFixtures.calendar(access: .notDetermined), reminders: PreviewFixtures.reminders())
        .frame(width: 350, height: 570)
}
#endif
