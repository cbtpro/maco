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
        DebugComponentBoundary("CalendarSettingsView") {
            VStack(alignment: .leading, spacing: spacing) {
                HStack {
                    Text(L10n.tr("日历设置")).font(.system(size: 23, weight: .medium))
                    Spacer()
                    Button(L10n.tr("完成")) { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(MacoButtonStyle(prominent: true))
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
            .frame(width: 540)
            .macoTheme()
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
    }

    private var settingsContent: some View {
        VStack(alignment: .leading, spacing: spacing) {
            VStack(alignment: .leading, spacing: 14) {
                MacoInspectorRow(title: "每周开始") {
                Picker(L10n.tr("每周开始"), selection: $model.firstWeekday) {
                    Text(L10n.tr("跟随系统")).tag(0)
                    ForEach(1...7, id: \.self) { weekday in
                        Text(model.calendar.standaloneWeekdaySymbols[weekday - 1]).tag(weekday)
                    }
                }.labelsHidden().frame(width: 210)
                }
                MacoInspectorRow(title: "日程显示天数") {
                Picker(L10n.tr("日程显示天数"), selection: $model.agendaDays) {
                    ForEach([1, 3, 7, 14, 31], id: \.self) { days in
                        Text(L10n.days(days)).tag(days)
                    }
                }.labelsHidden().frame(width: 210)
                }
                MacoInspectorRow(title: "节假日地区") {
                Picker(L10n.tr("节假日地区"), selection: $model.decorations.holidayRegion) {
                    ForEach(CalendarHolidayRegion.allCases) { region in
                        Text(region.title).tag(region)
                    }
                }.labelsHidden().frame(width: 210)
                }
                Divider()
                Toggle(L10n.tr("高亮周末"), isOn: $model.decorations.highlightWeekends)
                Toggle(L10n.tr(model.decorations.holidayRegion == .hongKong ? "显示公众假期与补假" : "显示节假日与补班"), isOn: $model.decorations.showHolidays)
                Toggle(L10n.tr("显示农历"), isOn: $model.decorations.showLunarDates)
                Toggle(L10n.tr("显示节气"), isOn: $model.decorations.showSolarTerms)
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
            .toggleStyle(.checkbox)
            .macoCard(padding: 16)
            Text(L10n.format("%@假期数据：%@；未收录年份不推算。", model.decorations.holidayRegion.title,
                             CalendarAlmanac.holidayYears(for: model.decorations.holidayRegion).map(String.init).joined(separator: "、")))
                .font(.caption).foregroundStyle(.secondary)
            if model.decorations.holidayRegion == .hongKong {
                Text(L10n.tr("香港采用政府公布的公众假期及补假，不安排内地式周末补班；每周日沿用周末高亮。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Text(L10n.tr("显示的日历")).font(.headline)
            if model.access != .authorized {
                Text(L10n.tr("请先在日历页面授权访问。")).foregroundStyle(.secondary)
            } else if model.sources.isEmpty {
                Text(L10n.tr("没有可用的日历。")).foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                    selectionHeader
                    ForEach(model.sources) { calendar in
                        selectionRow("\(calendar.title) · \(calendar.source)", visible: Binding(
                            get: { model.selectedCalendarIDs.contains(calendar.id) },
                            set: { model.setCalendar(calendar.id, selected: $0) }
                        ), marked: Binding(
                            get: { model.dotCalendarIDs.contains(calendar.id) },
                            set: { model.setCalendarDot(calendar.id, visible: $0) }
                        ))
                    }
                }.padding(12).macoCard(padding: 0)
            }
            if reminders.enabled {
                Divider()
                Text(L10n.tr("提醒事项列表")).font(.headline)
                if reminders.access == .authorized {
                    if reminders.lists.isEmpty {
                        Text(L10n.tr("没有可用的提醒事项列表。")).foregroundStyle(.secondary)
                    } else {
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                            selectionHeader
                            ForEach(reminders.lists) { list in
                                selectionRow("\(list.title) · \(list.source)", visible: Binding(
                                    get: { reminders.selectedListIDs.contains(list.id) },
                                    set: { reminders.setList(list.id, selected: $0) }
                                ), marked: Binding(
                                    get: { reminders.dotListIDs.contains(list.id) },
                                    set: { reminders.setListDot(list.id, visible: $0) }
                                ))
                            }
                        }.padding(12).macoCard(padding: 0)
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
    private var selectionHeader: some View {
        GridRow {
            Text(L10n.tr("来源")).frame(maxWidth: .infinity, alignment: .leading)
            Text(L10n.tr("显示")).frame(width: 44)
            Text(L10n.tr("标记")).frame(width: 44)
        }.font(.caption).foregroundStyle(MacoPalette.secondary)
    }
    private func selectionRow(_ title: String, visible: Binding<Bool>, marked: Binding<Bool>) -> some View {
        GridRow {
            Text(title).font(.callout).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            Toggle(title, isOn: visible).labelsHidden().toggleStyle(.checkbox).frame(width: 44)
            Toggle(L10n.tr("标记") + " · " + title, isOn: marked).labelsHidden().toggleStyle(.checkbox)
                .frame(width: 44).disabled(!visible.wrappedValue)
        }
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
