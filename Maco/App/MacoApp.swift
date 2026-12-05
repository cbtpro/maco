import SwiftUI

@main
struct MacoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = AppCoordinator()
    @StateObject private var monitor = MonitorStore.shared

    var body: some Scene {
        Window("Maco", id: "main") {
            RootView(coordinator: coordinator)
                .frame(minWidth: 760, minHeight: 520)
        }

        MenuBarExtra("Maco", systemImage: "m.square") {
            MenuBarView(coordinator: coordinator, store: monitor)
        }
    }
}
