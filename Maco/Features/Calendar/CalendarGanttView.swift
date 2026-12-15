import AppKit
import Combine
import SwiftUI

struct CalendarGanttView: View {
    @ObservedObject private var model: CalendarViewModel
    @ObservedObject private var reminders: ReminderViewModel
    @StateObject private var timeline: CalendarGanttViewModel
    @Environment(\.dismiss) private var dismiss
    private let onOpenCalendar: (() -> Void)?
    @State private var search = ""
    @State private var multiDayOnly = false
    @State private var selectedEvent: CalendarEntry?

    init(model: CalendarViewModel? = nil, reminders: ReminderViewModel? = nil, service: CalendarServing? = nil, reminderService: RemindersServing? = nil, onOpenCalendar: (() -> Void)? = nil) {
        let model = model ?? CalendarViewModel.shared
        self.model = model
        self.onOpenCalendar = onOpenCalendar
        self.reminders = reminders ?? ReminderViewModel.shared
        _timeline = StateObject(wrappedValue: CalendarGanttViewModel(start: model.selectedDate, service: service, reminderService: reminderService))
    }

    private var tasks: [CalendarTimelineTask] {
        let filtered = timeline.tasks.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
        if !multiDayOnly { return filtered }
        return CalendarTimelineLayout(tasks: filtered, start: timeline.startDate, dayCount: timeline.dayCount,
                                      calendar: model.calendar, multiDayOnly: true).placements.map(\.task)
    }

    var body: some View {
        DebugComponentBoundary("CalendarGanttView") {
            VStack(alignment: .leading, spacing: 18) {
                MacoPageHeader("任务甘特图", subtitle: "跨天任务以泳道呈现；日历与甘特图双向切换。")
                HStack {
                    Button {
                        model.select(timeline.startDate)
                        if let onOpenCalendar { onOpenCalendar() }
                        else { dismiss() }
                    } label: {
                        Label(L10n.tr("返回日历"), systemImage: "calendar")
                    }
                    .help(L10n.tr("返回日历"))
                    Spacer()
                    if timeline.isLoading { ProgressView().controlSize(.small) }
                    Button { move(-timeline.dayCount) } label: { Image(systemName: "chevron.left") }
                    Button(L10n.tr("今天")) { timeline.startDate = Date() }
                    Button { move(timeline.dayCount) } label: { Image(systemName: "chevron.right") }
                }
                HStack {
                    DatePicker(L10n.tr("开始"), selection: $timeline.startDate, displayedComponents: .date)
                    Picker(L10n.tr("时间范围"), selection: $timeline.dayCount) {
                        ForEach([7, 14, 31], id: \.self) { days in Text(L10n.days(days)).tag(days) }
                    }
                    .frame(width: 180)
                }
                HStack {
                    TextField(L10n.tr("搜索任务"), text: $search).textFieldStyle(.roundedBorder)
                    Toggle(L10n.tr("仅跨天任务"), isOn: $multiDayOnly)
                }
                if model.access != .authorized {
                    HStack {
                        Text(L10n.tr("授权后可查看和管理系统日历中的日程。")).font(.callout).foregroundStyle(.secondary)
                        if model.access == .notDetermined || model.access == .writeOnly {
                            CalendarAuthorizationButton(model: model)
                        } else {
                            Button(L10n.tr("打开系统设置")) {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") { NSWorkspace.shared.open(url) }
                            }
                        }
                    }
                }
                if tasks.isEmpty {
                    Text(L10n.tr("此时间范围内没有任务")).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    CalendarGanttChart(tasks: tasks, start: timeline.startDate, dayCount: timeline.dayCount,
                                       calendar: model.calendar, localization: L10n.current, decorations: model.decorations,
                                       onSelect: { task in selectedEvent = timeline.events.first { $0.id == task.id } })
                }
                Text(L10n.tr("条带表示日程时间范围，菱形表示提醒事项到期日。")).font(.caption).foregroundStyle(.secondary)
            }
            .padding(24)
            .navigationTitle(L10n.tr("任务甘特图"))
            .onAppear { model.refresh(); reminders.refresh(); refresh() }
            .onChange(of: timeline.startDate) { _ in refresh() }
            .onChange(of: timeline.dayCount) { _ in refresh() }
            .onChange(of: model.selectedDate) { timeline.startDate = $0 }
            .onReceive(model.objectWillChange.merge(with: reminders.objectWillChange)
                .debounce(for: .milliseconds(200), scheduler: RunLoop.main)) { _ in refresh() }
            .sheet(item: $selectedEvent) { event in
                CalendarEventDetailView(event: event) { span in timeline.delete(event, span: span, model: model, reminders: reminders) }
            }
            .alert(L10n.tr("日历操作失败"), isPresented: Binding(get: { timeline.errorMessage != nil || model.errorMessage != nil }, set: { if !$0 { timeline.errorMessage = nil; model.errorMessage = nil } })) {
                Button(L10n.tr("好")) { timeline.errorMessage = nil; model.errorMessage = nil }
            } message: { Text(timeline.errorMessage ?? model.errorMessage ?? "") }
        }
    }

    private func refresh() { timeline.refresh(model: model, reminders: reminders) }
    private func move(_ days: Int) {
        if let date = model.calendar.date(byAdding: .day, value: days, to: timeline.startDate) { timeline.startDate = date }
    }
}
