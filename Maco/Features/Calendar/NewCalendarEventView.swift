import SwiftUI

struct NewCalendarEventView: View {
    @ObservedObject var model: CalendarViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var calendarID: String
    @State private var start: Date
    @State private var end: Date
    @State private var isAllDay = false
    @State private var location = ""
    @State private var notes = ""
    @State private var url = ""
    @State private var recurrence: EventRepeat = .none
    @State private var hasRecurrenceEnd = false
    @State private var recurrenceEnd: Date
    @State private var alertMinutes = -1
    @State private var errorMessage: String?

    init(model: CalendarViewModel) {
        self.model = model
        let start = model.calendar.date(bySettingHour: 9, minute: 0, second: 0, of: model.selectedDate) ?? model.selectedDate
        _start = State(initialValue: start)
        _end = State(initialValue: start.addingTimeInterval(3600))
        _recurrenceEnd = State(initialValue: start)
        _calendarID = State(initialValue: model.sources.first(where: \.canWrite)?.id ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("新建日程").font(.title2.bold())
            ScrollView {
                Form {
                    TextField("标题", text: $title)
                    Picker("日历", selection: $calendarID) {
                        ForEach(model.sources.filter(\.canWrite)) { calendar in
                            Text("\(calendar.title) · \(calendar.source)").tag(calendar.id)
                        }
                    }
                    Toggle("全天", isOn: $isAllDay)
                    DatePicker("开始", selection: $start, displayedComponents: isAllDay ? [.date] : [.date, .hourAndMinute])
                    DatePicker("结束", selection: $end, displayedComponents: isAllDay ? [.date] : [.date, .hourAndMinute])
                    Picker("重复", selection: $recurrence) {
                        ForEach(EventRepeat.allCases) { value in Text(value.title).tag(value) }
                    }
                    if recurrence != .none {
                        Toggle("指定重复结束日期", isOn: $hasRecurrenceEnd)
                        if hasRecurrenceEnd {
                            DatePicker("重复结束", selection: $recurrenceEnd, displayedComponents: .date)
                        }
                    }
                    Picker("提醒", selection: $alertMinutes) {
                        Text("无").tag(-1)
                        Text("开始时").tag(0)
                        Text("提前 5 分钟").tag(5)
                        Text("提前 15 分钟").tag(15)
                        Text("提前 30 分钟").tag(30)
                        Text("提前 1 小时").tag(60)
                        Text("提前 1 天").tag(1440)
                    }
                    TextField("地点", text: $location)
                    TextField("网址", text: $url)
                    TextField("备注", text: $notes)
                }
            }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || calendarID.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 440, height: 520)
        .alert("无法保存日程", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func save() {
        let startDate = isAllDay ? model.calendar.startOfDay(for: start) : start
        let endDate: Date
        if isAllDay {
            guard model.calendar.startOfDay(for: end) >= startDate,
                  let nextDay = model.calendar.date(byAdding: .day, value: 1, to: model.calendar.startOfDay(for: end)) else {
                errorMessage = CalendarError.invalidEvent.localizedDescription
                return
            }
            endDate = nextDay
        } else {
            endDate = end
        }
        guard !hasRecurrenceEnd || recurrence == .none ||
                model.calendar.startOfDay(for: recurrenceEnd) >= model.calendar.startOfDay(for: startDate) else {
            errorMessage = CalendarError.invalidEvent.localizedDescription
            return
        }
        let draft = NewCalendarEvent(
            title: title, calendarID: calendarID, start: startDate, end: endDate, isAllDay: isAllDay,
            location: location, notes: notes, url: url.trimmingCharacters(in: .whitespacesAndNewlines),
            recurrence: recurrence, recurrenceEnd: hasRecurrenceEnd && recurrence != .none ? recurrenceEnd : nil,
            alertOffset: alertMinutes < 0 ? nil : TimeInterval(-alertMinutes * 60)
        )
        if model.create(draft) {
            dismiss()
        } else {
            errorMessage = model.errorMessage
            model.errorMessage = nil
        }
    }
}

struct CalendarEventDetailView: View {
    let event: CalendarEntry
    let onDelete: (CalendarDeleteSpan) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(event.title).font(.title2.bold())
            Text(event.calendarTitle).foregroundStyle(.secondary)
            Text(event.isAllDay ? "全天" : "\(event.start.formatted(date: .abbreviated, time: .shortened)) – \(event.end.formatted(date: .abbreviated, time: .shortened))")
            if let location = event.location, !location.isEmpty { Label(location, systemImage: "location") }
            if let notes = event.notes, !notes.isEmpty { Text(notes).textSelection(.enabled) }
            if let url = event.url { Link(url.absoluteString, destination: url) }
            Spacer()
            HStack {
                if event.canDelete {
                    Button("删除…", role: .destructive) { confirmingDelete = true }
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 380)
        .frame(minHeight: 240)
        .confirmationDialog("删除日程？", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button(event.isRecurring ? "删除此日程" : "删除", role: .destructive) {
                onDelete(.occurrence)
                dismiss()
            }
            if event.isRecurring {
                Button("删除此日程及未来重复日程", role: .destructive) {
                    onDelete(.future)
                    dismiss()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作会修改系统日历，无法在 Maco 中撤销。")
        }
    }
}

#if DEBUG
@available(macOS 14.0, *)
#Preview("新建日程") {
    NewCalendarEventView(model: PreviewFixtures.calendar())
}

@available(macOS 14.0, *)
#Preview("日程详情") {
    CalendarEventDetailView(event: PreviewFixtures.event()) { _ in }
}
#endif
