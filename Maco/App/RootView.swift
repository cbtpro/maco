import SwiftUI

struct RootView: View {
    @ObservedObject var coordinator: AppCoordinator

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
                    OverviewView()
                } else if section == .network {
                    NetworkMonitoringView()
                } else if section == .calendar {
                    CalendarPanelView()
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
