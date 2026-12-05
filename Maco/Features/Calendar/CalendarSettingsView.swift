import AppKit
import SwiftUI

struct CalendarSettingsView: View {
    @ObservedObject var model: CalendarViewModel
    @ObservedObject var reminders: ReminderViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var sectionHeights: [CalendarSettingsSection: CGFloat] = [:]

    private let maximumHeight: CGFloat = 620
    private let padding: CGFloat = 24
    private let spacing: CGFloat = 16

    private var contentHeight: CGFloat {
        let availableHeight = maximumHeight - padding * 2 - spacing - (sectionHeights[.header] ?? 0)
        return min(sectionHeights[.content] ?? 0, max(0, availableHeight))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            HStack {
                Text(L10n.tr("日历设置")).font(.title2.bold())
                Spacer()
                Button(L10n.tr("完成")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: CalendarSettingsHeightKey.self, value: [.header: geometry.size.height])
                }
            }
            ScrollView {
                settingsContent
                    .fixedSize(horizontal: false, vertical: true)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: CalendarSettingsHeightKey.self, value: [.content: geometry.size.height])
                        }
                    }
            }
            .frame(height: contentHeight)
        }
        .padding(padding)
        .frame(width: 430)
        .onPreferenceChange(CalendarSettingsHeightKey.self) { sectionHeights = $0 }
        .alert(L10n.tr("提醒事项操作失败"), isPresented: Binding(
            get: { reminders.errorMessage != nil },
            set: { if !$0 { reminders.errorMessage = nil } }
        )) {
            Button(L10n.tr("好")) { reminders.errorMessage = nil }
        } message: {
            Text(reminders.errorMessage ?? "")
        }
    }

    private var settingsContent: some View {
        VStack(alignment: .leading, spacing: spacing) {
            Form {
                Picker(L10n.tr("每周开始"), selection: $model.firstWeekday) {
                    Text(L10n.tr("跟随系统")).tag(0)
                    ForEach(1...7, id: \.self) { weekday in
                        Text(model.calendar.standaloneWeekdaySymbols[weekday - 1]).tag(weekday)
                    }
                }
                Picker(L10n.tr("日程显示天数"), selection: $model.agendaDays) {
                    ForEach([1, 3, 7, 14, 31], id: \.self) { days in
                        Text(L10n.days(days)).tag(days)
                    }
                }
                Toggle(L10n.tr("在日期下显示日程标记"), isOn: $model.showEventDots)
                Toggle(L10n.tr("显示周数"), isOn: $model.showWeekNumbers)
                Toggle(L10n.tr("显示日程地点"), isOn: $model.showLocations)
                Toggle(L10n.tr("显示没有日程的日期"), isOn: $model.showEmptyDays)
                Toggle(L10n.tr("显示提醒事项"), isOn: Binding(
                    get: { reminders.enabled },
                    set: { enabled in Task { await reminders.setEnabled(enabled) } }
                ))
                if reminders.enabled {
                    Toggle(L10n.tr("显示已完成的提醒事项"), isOn: $reminders.showCompleted)
                }
            }
            Divider()
            Text(L10n.tr("显示的日历")).font(.headline)
            if model.access != .authorized {
                Text(L10n.tr("请先在日历页面授权访问。")).foregroundStyle(.secondary)
            } else if model.sources.isEmpty {
                Text(L10n.tr("没有可用的日历。")).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading) {
                    ForEach(model.sources) { calendar in
                        HStack {
                            Toggle("\(calendar.title) · \(calendar.source)", isOn: Binding(
                                get: { model.selectedCalendarIDs.contains(calendar.id) },
                                set: { model.setCalendar(calendar.id, selected: $0) }
                            ))
                            Toggle(L10n.tr("标记"), isOn: Binding(
                                get: { model.dotCalendarIDs.contains(calendar.id) },
                                set: { model.setCalendarDot(calendar.id, visible: $0) }
                            ))
                            .disabled(!model.selectedCalendarIDs.contains(calendar.id))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if reminders.enabled {
                Divider()
                Text(L10n.tr("提醒事项列表")).font(.headline)
                if reminders.access == .authorized {
                    if reminders.lists.isEmpty {
                        Text(L10n.tr("没有可用的提醒事项列表。")).foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading) {
                            ForEach(reminders.lists) { list in
                                HStack {
                                    Toggle("\(list.title) · \(list.source)", isOn: Binding(
                                        get: { reminders.selectedListIDs.contains(list.id) },
                                        set: { reminders.setList(list.id, selected: $0) }
                                    ))
                                    Toggle(L10n.tr("标记"), isOn: Binding(
                                        get: { reminders.dotListIDs.contains(list.id) },
                                        set: { reminders.setListDot(list.id, visible: $0) }
                                    ))
                                    .disabled(!reminders.selectedListIDs.contains(list.id))
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    Text(L10n.tr("提醒事项权限未授予；它与日历权限相互独立。"))
                        .foregroundStyle(.secondary)
                    if reminders.access == .notDetermined {
                        Button(L10n.tr("授权提醒事项")) { Task { await reminders.setEnabled(true) } }
                    } else {
                        Button(L10n.tr("打开系统设置")) {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private enum CalendarSettingsSection: Hashable {
    case header
    case content
}

private struct CalendarSettingsHeightKey: PreferenceKey {
    static let defaultValue: [CalendarSettingsSection: CGFloat] = [:]

    static func reduce(value: inout [CalendarSettingsSection: CGFloat], nextValue: () -> [CalendarSettingsSection: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

#if DEBUG
@available(macOS 14.0, *)
#Preview("日历设置") {
    CalendarSettingsView(model: PreviewFixtures.calendar(), reminders: PreviewFixtures.reminders())
}
#endif
