import SwiftUI

@main
struct MacoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #if MACO_TEST_HOST
    var body: some Scene { Settings { EmptyView() } }
    #else
    @StateObject private var coordinator = AppCoordinator()
    @StateObject private var monitor = MonitorStore.shared
    @StateObject private var calendarClock = CalendarMenuClock()
    @StateObject private var countdown = CountdownTimer.shared
    @StateObject private var widgetPublisher = CalendarWidgetPublisher(reminders: .shared)

    var body: some Scene {
        Window("Maco", id: "main") {
            RootView(coordinator: coordinator)
                .environment(\.locale, L10n.locale)
                .frame(minWidth: 760, minHeight: 520)
        }

        Settings {
            GeneralSettingsView().environment(\.locale, L10n.locale)
        }

        MenuBarExtra {
            MenuBarView(coordinator: coordinator, store: monitor, countdown: countdown)
                .environment(\.locale, L10n.locale)
        } label: {
            Image(systemName: "m.square")
                .font(.system(size: 16, weight: .regular))
                .accessibilityLabel("Maco")
        }

        MenuBarExtra {
            CalendarPanelView(compact: true, onOpenGantt: { coordinator.selection = .gantt })
                .environment(\.locale, L10n.locale)
                .frame(width: 350, height: 570)
        } label: {
            Text(calendarClock.date, format: .dateTime.month().day().locale(L10n.locale))
        }
        .menuBarExtraStyle(.window)
    }
    #endif
}
