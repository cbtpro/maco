import SwiftUI

struct RootView: View {
    @ObservedObject var coordinator: AppCoordinator
    @Environment(\.openWindow) private var openWindow
    var overviewProvider: SystemOverviewProviding = LocalSystemOverviewProvider()
    var networkStore: MonitorStore?
    var calendarModel: CalendarViewModel?
    var reminderModel: ReminderViewModel?

    var body: some View {
        NavigationSplitView {
            List(AppSection.allCases, selection: $coordinator.selection) { section in
                Label(section.title, systemImage: section.symbol)
                    .tag(section)
            }
            .navigationTitle("Maco")
            .navigationSplitViewColumnWidth(min: 180, ideal: 210)
        } detail: {
            if let section = coordinator.selection {
                if section == .overview {
                    OverviewView(provider: overviewProvider)
                } else if section == .network {
                    NetworkMonitoringView(store: networkStore)
                } else if section == .calendar {
                    CalendarPanelView(model: calendarModel, reminders: reminderModel, onOpenGantt: { coordinator.selection = .gantt })
                } else if section == .gantt {
                    CalendarGanttView(model: calendarModel, reminders: reminderModel, onOpenCalendar: { coordinator.selection = .calendar })
                } else {
                    PlaceholderView(section: section)
                }
            } else {
                Text(L10n.tr("请选择一个模块"))
                    .foregroundStyle(.secondary)
            }
        }
        .onOpenURL { url in
            guard let date = CalendarWidgetLink.date(from: url) else { return }
            coordinator.selection = CalendarWidgetLink.destination(from: url) == .gantt ? .gantt : .calendar
            (calendarModel ?? CalendarViewModel.shared).select(date)
            openWindow(id: "main")
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }
}

#if DEBUG
@available(macOS 14.0, *)
#Preview("Maco 主窗口") {
    RootView(coordinator: AppCoordinator(), overviewProvider: PreviewFixtures.overview(),
             networkStore: PreviewFixtures.network(), calendarModel: PreviewFixtures.calendar(),
             reminderModel: PreviewFixtures.reminders())
        .frame(width: 1000, height: 680)
}
#endif
