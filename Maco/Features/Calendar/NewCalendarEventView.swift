import AppKit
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
    @State private var alertSelection = Array(repeating: EventAlertOption.none, count: 3)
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
        DebugComponentBoundary("NewCalendarEventView") {
            VStack(alignment: .leading, spacing: 16) {
                MacoSheetHeader(title: "新建日程", subtitle: "选择日历、时间与提醒，再保存到系统日历。", symbol: "calendar.badge.plus")
                ScrollView {
                    Form {
                        TextField(L10n.tr("标题"), text: $title)
                        Picker(L10n.tr("日历"), selection: $calendarID) {
                            ForEach(model.sources.filter(\.canWrite)) { calendar in
                                Text("\(calendar.title) · \(calendar.source)").tag(calendar.id)
                            }
                        }.frame(width: 260)
                        Toggle(L10n.tr("全天"), isOn: $isAllDay)
                            .onChange(of: isAllDay) { _ in
                                alertSelection = Array(repeating: EventAlertOption.none, count: 3)
                            }
                        DatePicker(L10n.tr("开始"), selection: $start, displayedComponents: isAllDay ? [.date] : [.date, .hourAndMinute])
                        DatePicker(L10n.tr("结束"), selection: $end, displayedComponents: isAllDay ? [.date] : [.date, .hourAndMinute])
                        Picker(L10n.tr("重复"), selection: $recurrence) {
                            ForEach(EventRepeat.allCases) { value in Text(value.title).tag(value) }
                        }.frame(width: 200)
                        if recurrence != .none {
                            Toggle(L10n.tr("指定重复结束日期"), isOn: $hasRecurrenceEnd)
                            if hasRecurrenceEnd {
                                DatePicker(L10n.tr("重复结束"), selection: $recurrenceEnd, displayedComponents: .date)
                            }
                        }
                        ForEach(0..<3, id: \.self) { index in
                            Picker(index == 0 ? L10n.tr("提醒") : L10n.format("额外提醒 %@", String(index)), selection: $alertSelection[index]) {
                                ForEach(EventAlertOption.options(allDay: isAllDay)) { option in
                                    Text(option.title).tag(option.id)
                                }
                            }.frame(width: 260)
                        }
                        TextField(L10n.tr("地点"), text: $location)
                        TextField(L10n.tr("网址"), text: $url)
                        TextField(L10n.tr("备注"), text: $notes)
                    }.textFieldStyle(.roundedBorder).padding(16).macoCard(padding: 0)
                }
                HStack {
                    Button(L10n.tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(L10n.tr("保存")) { save() }
                        .keyboardShortcut(.defaultAction).buttonStyle(MacoButtonStyle(prominent: true))
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || calendarID.isEmpty)
                }.macoInspectorFooter()
            }
            .macoSheet()
            .frame(width: 580, height: 620)
            .alert(L10n.tr("无法保存日程"), isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button(L10n.tr("好")) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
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
            alertOffsets: EventAlertOption.offsets(alertSelection, allDay: isAllDay)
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
        DebugComponentBoundary("CalendarEventDetailView") {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(event.title).font(.title2.bold())
                        Text(event.calendarTitle).foregroundStyle(.secondary)
                        Text(event.isAllDay ? L10n.tr("全天") : "\(L10n.date(event.start)) – \(L10n.date(event.end))")
                        if let location = event.location, !location.isEmpty { Label(location, systemImage: "location") }
                        if let notes = event.notes, !notes.isEmpty { Text(notes).textSelection(.enabled) }
                        if let url = event.url { Link(url.absoluteString, destination: url) }
                        if let meeting = event.meetingURL {
                            HStack {
                                Label(L10n.tr("会议"), systemImage: "video")
                                Spacer()
                                if ["http", "https"].contains(meeting.scheme?.lowercased() ?? "") {
                                    Button(L10n.tr("复制链接")) { MeetingLink.copy(meeting) }
                                }
                                Button(L10n.tr("加入")) { MeetingLink.open(meeting) }
                            }
                        }
                        if !event.attendees.isEmpty {
                            Text(L10n.tr("参与者")).font(.headline)
                            ForEach(event.attendees) { attendee in
                                HStack {
                                    Text(attendee.name + (attendee.isCurrentUser ? L10n.tr("（我）") : ""))
                                    Spacer()
                                    Text(attendee.status).foregroundStyle(.secondary)
                                }
                            }
                            if event.additionalAttendeeCount > 0 {
                                Text(L10n.format("另有 %@ 位参与者", String(event.additionalAttendeeCount)))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer()
                HStack {
                    if event.canDelete {
                        Button(L10n.tr("删除…"), role: .destructive) { confirmingDelete = true }
                    }
                    Spacer()
                    Button(L10n.tr("完成")) { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
            .macoSheet()
            .frame(width: 500)
            .frame(minHeight: 240)
            .frame(maxHeight: 700)
            .confirmationDialog(L10n.tr("删除日程？"), isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button(event.isRecurring ? L10n.tr("删除此日程") : L10n.tr("删除"), role: .destructive) {
                    onDelete(.occurrence)
                    dismiss()
                }
                if event.isRecurring {
                    Button(L10n.tr("删除此日程及未来重复日程"), role: .destructive) {
                        onDelete(.future)
                        dismiss()
                    }
                }
                Button(L10n.tr("取消"), role: .cancel) {}
            } message: {
                Text(L10n.tr("此操作会修改系统日历，无法在 Maco 中撤销。"))
            }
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
