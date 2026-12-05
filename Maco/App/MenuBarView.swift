import AppKit
import SwiftUI

struct MenuBarView: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var store: MonitorStore

    var body: some View {
        Label("网络：\(store.networkStatus.label)", systemImage: store.networkStatus.icon)
        if let latency = store.currentLatencyMs {
            Text(String(format: "参考延迟：%.0f ms", latency))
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
        Button("打开 Maco") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("网络监控…") {
            coordinator.selection = .network
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("立即检测") {
            Task { await store.runChecks(force: true) }
        }
        .disabled(store.isChecking)

        Divider()

        Button("退出 Maco") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private func targetStatus(_ target: MonitorTarget) -> String {
        guard target.isEnabled else { return " · 已暂停" }
        if let latency = target.latencyMs {
            return String(format: " · %.0f ms", latency)
        }
        return target.isOnline == false ? " · 离线" : " · 未检测"
    }
}
