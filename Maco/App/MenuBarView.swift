import AppKit
import SwiftUI

struct MenuBarView: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("打开 Maco") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }

        Divider()

        Button("退出 Maco") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
