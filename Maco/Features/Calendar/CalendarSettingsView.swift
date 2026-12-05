import SwiftUI

struct CalendarSettingsView: View {
    @ObservedObject var model: CalendarViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("日历设置").font(.title2.bold())
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Form {
                Picker("每周开始", selection: $model.firstWeekday) {
                    Text("跟随系统").tag(0)
                    ForEach(1...7, id: \.self) { weekday in
                        Text(Calendar.current.standaloneWeekdaySymbols[weekday - 1]).tag(weekday)
                    }
                }
                Picker("日程显示天数", selection: $model.agendaDays) {
                    ForEach([1, 3, 7, 14, 31], id: \.self) { days in
                        Text("\(days) 天").tag(days)
                    }
                }
                Toggle("在日期下显示日程标记", isOn: $model.showEventDots)
                Toggle("显示周数", isOn: $model.showWeekNumbers)
                Toggle("显示日程地点", isOn: $model.showLocations)
                Toggle("显示没有日程的日期", isOn: $model.showEmptyDays)
            }
            Divider()
            Text("显示的日历").font(.headline)
            if model.access != .authorized {
                Text("请先在日历页面授权访问。").foregroundStyle(.secondary)
            } else if model.sources.isEmpty {
                Text("没有可用的日历。").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading) {
                        ForEach(model.sources) { calendar in
                            Toggle("\(calendar.title) · \(calendar.source)", isOn: Binding(
                                get: { model.selectedCalendarIDs.contains(calendar.id) },
                                set: { model.setCalendar(calendar.id, selected: $0) }
                            ))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(24)
        .frame(width: 430, height: 480)
    }
}

#if DEBUG
@available(macOS 14.0, *)
#Preview("日历设置") {
    CalendarSettingsView(model: PreviewFixtures.calendar())
}
#endif
