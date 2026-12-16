import SwiftUI

@main
struct MacoLauncher {
    static func main() {
        #if !MACO_TEST_HOST
        if CommandLine.arguments.contains("--view-background-migrations") {
            let app = NSApplication.shared
            let viewer = BackgroundMigrationViewerDelegate()
            app.delegate = viewer
            app.setActivationPolicy(.regular)
            withExtendedLifetime(viewer) { app.run() }
            return
        }
        #endif
        MacoApp.main()
    }
}

struct MacoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #if MACO_TEST_HOST
    var body: some Scene { Settings { EmptyView() } }
    #else
    #if DEBUG
    @AppStorage(ComponentDebugSettings.key) private var componentDebugEnabled = ComponentDebugSettings.defaultEnabled
    #endif
    @StateObject private var shortcuts = ShortcutSettings.shared
    @StateObject private var coordinator = AppCoordinator()
    @StateObject private var monitor = MonitorStore.shared
    @StateObject private var calendarClock = CalendarMenuClock()
    @StateObject private var countdown = CountdownTimer.shared
    @StateObject private var widgetPublisher = CalendarWidgetPublisher(reminders: .shared)

    var body: some Scene {
        Window("Maco", id: "main") {
            RootView(coordinator: coordinator)
                .modifier(ShortcutActivationHost(settings: shortcuts, coordinator: coordinator))
                .task { await WebNativeOperationsHost.shared.maintainRegistration() }
                .environment(\.locale, L10n.locale)
                .frame(minWidth: 820, maxWidth: .infinity, minHeight: 540, maxHeight: .infinity)
                .macoManagedWindow("MacoMainWorkspace", minimumSize: NSSize(width: 820, height: 540))
        }
        .defaultPosition(.center)
        .defaultSize(width: 1180, height: 780)
        .windowResizability(.contentMinSize)

        .commands {
            MacoSettingsCommands()
            MacoShortcutCommands(settings: shortcuts, coordinator: coordinator)
            #if DEBUG
            CommandMenu(L10n.tr("开发")) {
                Toggle(L10n.tr("显示组件名称"), isOn: $componentDebugEnabled)
                    .keyboardShortcut("i", modifiers: [.command, .option, .shift])
            }
            #endif
        }

        Window(L10n.tr("设置"), id: "settings") {
            MacoSettingsView().environment(\.locale, L10n.locale).macoTheme()
        }
        .defaultPosition(.center)
        .defaultSize(width: 900, height: 680)
        .windowResizability(.contentMinSize)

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
                .macoTheme()
        } label: {
            Text(calendarClock.date, format: .dateTime.month().day().locale(L10n.locale))
        }
        .menuBarExtraStyle(.window)
    }
    #endif
}

#if !MACO_TEST_HOST
/// An independent read-only window can inspect an existing migration without restarting it.
@MainActor
private final class BackgroundMigrationViewerDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let appItem = NSMenuItem(); menu.addItem(appItem)
        let appMenu = NSMenu(); appItem.submenu = appMenu
        appMenu.addItem(withTitle: L10n.tr("关闭查看窗口"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let windowItem = NSMenuItem(); menu.addItem(windowItem)
        let windowMenu = NSMenu(title: L10n.tr("窗口")); windowItem.submenu = windowMenu
        windowMenu.addItem(withTitle: L10n.tr("关闭查看窗口"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.mainMenu = menu
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1050, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = L10n.tr("后台迁移任务") + " · " + L10n.tr("只读")
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: BackgroundMigrationTasksView().environment(\.locale, L10n.locale).macoTheme())
        MacoWindowLayout.configure(window, autosaveName: "MacoBackgroundViewer", minimumContentSize: NSSize(width: 800, height: 540))
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
#endif
