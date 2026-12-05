import AppKit
import SwiftUI

struct CalendarPanelView: View {
    @ObservedObject private var model: CalendarViewModel
    @State private var showingSettings = false
    @State private var showingNewEvent = false
    @State private var selectedEvent: CalendarEntry?

    init(model: CalendarViewModel? = nil) {
        self.model = model ?? CalendarViewModel.shared
    }

    var body: some View {
        VStack(spacing: 12) {
            header
            weekdayHeader
            monthGrid
            Divider()
            agenda
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { model.refresh() }
        .sheet(isPresented: $showingSettings) { CalendarSettingsView(model: model) }
        .sheet(isPresented: $showingNewEvent) { NewCalendarEventView(model: model) }
        .sheet(item: $selectedEvent) { event in
            CalendarEventDetailView(event: event) { span in
                model.delete(event, span: span)
            }
        }
        .alert("日历操作失败", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("好") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var header: some View {
        HStack {
            Button { model.moveMonth(-1) } label: { Image(systemName: "chevron.left") }
                .help("上个月")
            Text(model.displayedMonth, format: .dateTime.year().month(.wide))
                .font(.headline)
                .frame(maxWidth: .infinity)
            Button { model.moveMonth(1) } label: { Image(systemName: "chevron.right") }
                .help("下个月")
            Button("今天") { model.select(Date()) }
            Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                .help("日历设置")
        }
        .buttonStyle(.borderless)
    }

    private var weekdayHeader: some View {
        HStack(spacing: 0) {
            if model.showWeekNumbers {
                Text("周").frame(width: 26)
            }
            ForEach(Array(model.grid.weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                Text(symbol).frame(maxWidth: .infinity)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var monthGrid: some View {
        VStack(spacing: 2) {
            ForEach(0..<6, id: \.self) { week in
                HStack(spacing: 0) {
                    if model.showWeekNumbers, model.grid.days.count == 42 {
                        Text("\(model.calendar.component(.weekOfYear, from: model.grid.days[week * 7]))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: 26)
                    }
                    ForEach(Array(model.grid.days.dropFirst(week * 7).prefix(7)), id: \.self) { day in
                        dayButton(day)
                    }
                }
            }
        }
    }

    private func dayButton(_ day: Date) -> some View {
        let selected = model.calendar.isDate(day, inSameDayAs: model.selectedDate)
        let thisMonth = model.calendar.isDate(day, equalTo: model.displayedMonth, toGranularity: .month)
        return Button {
            model.select(day)
        } label: {
            VStack(spacing: 1) {
                Text("\(model.calendar.component(.day, from: day))")
                    .font(.system(size: 13, weight: model.calendar.isDateInToday(day) ? .bold : .regular))
                Circle()
                    .fill(model.showEventDots && !model.events(on: day).isEmpty ? Color.accentColor : .clear)
                    .frame(width: 4, height: 4)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 31)
            .background(selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .opacity(thisMonth ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
    }

    private var agenda: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("日程").font(.headline)
                Spacer()
                if model.access == .authorized {
                    Button { showingNewEvent = true } label: {
                        Label("新建日程", systemImage: "plus")
                    }
                    .disabled(!model.sources.contains(where: \.canWrite))
                }
            }
            if model.access != .authorized {
                accessView
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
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
            Text("授权后可查看和管理系统日历中的日程。")
                .foregroundStyle(.secondary)
            if model.access == .notDetermined || model.access == .writeOnly {
                Button("授权访问日历") { Task { await model.requestAccess() } }
            } else {
                Text("日历访问受限或已被拒绝。")
                    .foregroundStyle(.secondary)
                Button("打开系统设置") {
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
        if !items.isEmpty || model.showEmptyDays || model.calendar.isDate(day, inSameDayAs: model.selectedDate) {
            VStack(alignment: .leading, spacing: 5) {
                Text(day, format: .dateTime.month().day().weekday(.wide))
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                if items.isEmpty {
                    Text("没有日程").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(items) { event in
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
                            Text(event.isAllDay ? "全天" : event.start.formatted(date: .omitted, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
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
    CalendarPanelView(model: PreviewFixtures.calendar())
        .frame(width: 350, height: 570)
}

@available(macOS 14.0, *)
#Preview("日历 · 未授权") {
    CalendarPanelView(model: PreviewFixtures.calendar(access: .notDetermined))
        .frame(width: 350, height: 570)
}
#endif
