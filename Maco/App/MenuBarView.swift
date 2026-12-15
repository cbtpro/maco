import AppKit
import SwiftUI

struct MenuBarView: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var store: MonitorStore
    @ObservedObject var countdown: CountdownTimer
    @ObservedObject private var migrationWindow = MigrationTaskWindowController.shared

    var body: some View {
        DebugComponentBoundary("MenuBarView") {
            Label(L10n.format("网络：%@", store.networkStatus.label), systemImage: store.networkStatus.icon)
            if let latency = store.currentLatencyMs {
                Text(String(format: L10n.tr("参考延迟：%.0f ms"), latency))
            }
            if !store.targets.isEmpty {
                Divider()
                ForEach(store.targets) { target in
                    Label(target.name + targetStatus(target), systemImage: target.isEnabled ? (target.isOnline == true ? "checkmark.circle" : (target.isOnline == false ? "xmark.circle" : "questionmark.circle")) : "pause.circle")
                }
            }
            if !store.events.isEmpty {
                Divider()
                ForEach(store.events.prefix(5)) { event in
                    Label(event.title, systemImage: event.icon)
                }
            }
            Divider()
            Button(L10n.tr("打开 Maco")) {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            if migrationWindow.hasSession {
                Button(L10n.tr("显示任务窗口")) { migrationWindow.showCurrent() }
            }
            Button(L10n.tr("网络监控…")) {
                coordinator.selection = .network
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            Button(L10n.tr("立即检测")) {
                Task { await store.runChecks(force: true) }
            }
            .disabled(store.isChecking)

            Divider()

            Menu(L10n.tr("倒计时")) {
                if countdown.isRunning {
                    Button(L10n.format("取消倒计时 · %@", countdown.remainingText)) { countdown.cancel() }
                } else {
                    Picker(L10n.tr("时长"), selection: $countdown.durationMinutes) {
                        ForEach(1...60, id: \.self) { minutes in
                            Text(L10n.format("%@ 分钟", String(minutes))).tag(minutes)
                        }
                    }
                    Button(L10n.format("开始 %@ 分钟倒计时", String(countdown.durationMinutes))) { countdown.start() }
                }
            }
            Divider()

            if #available(macOS 14.0, *) {
                SettingsLink { Text(L10n.tr("设置…")) }
            } else {
                Button(L10n.tr("设置…")) {
                    NSApp.activate(ignoringOtherApps: true)
                    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                }
            }

            Button(L10n.tr("退出 Maco")) {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }

    private func targetStatus(_ target: MonitorTarget) -> String {
        guard target.isEnabled else { return L10n.tr(" · 已暂停") }
        if let latency = target.latencyMs {
            return String(format: " · %.0f ms", latency)
        }
        return target.isOnline == false ? L10n.tr(" · 离线") : L10n.tr(" · 未检测")
    }
}
