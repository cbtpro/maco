import SwiftUI

@main
struct MacoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = AppCoordinator()
    @StateObject private var monitor = MonitorStore.shared
    @StateObject private var calendarClock = CalendarMenuClock()

    var body: some Scene {
        Window("Maco", id: "main") {
            RootView(coordinator: coordinator)
                .frame(minWidth: 760, minHeight: 520)
        }

        MenuBarExtra {
            MenuBarView(coordinator: coordinator, store: monitor)
        } label: {
            Image(systemName: "m.square")
                .font(.system(size: 16, weight: .regular))
                .accessibilityLabel("Maco")
        }

        MenuBarExtra {
            CalendarPanelView()
                .frame(width: 350, height: 570)
        } label: {
            Text(calendarClock.date, format: .dateTime.month().day())
        }
        .menuBarExtraStyle(.window)
    }
}
