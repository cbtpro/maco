import SwiftUI

struct RootView: View {
    @ObservedObject var coordinator: AppCoordinator
    var overviewProvider: SystemOverviewProviding = LocalSystemOverviewProvider()
    var networkStore: MonitorStore?
    var calendarModel: CalendarViewModel?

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
                    CalendarPanelView(model: calendarModel)
                } else {
                    PlaceholderView(section: section)
                }
            } else {
                Text("请选择一个模块")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

#if DEBUG
@available(macOS 14.0, *)
#Preview("Maco 主窗口") {
    RootView(coordinator: AppCoordinator(), overviewProvider: PreviewFixtures.overview(),
             networkStore: PreviewFixtures.network(), calendarModel: PreviewFixtures.calendar())
        .frame(width: 1000, height: 680)
}
#endif
