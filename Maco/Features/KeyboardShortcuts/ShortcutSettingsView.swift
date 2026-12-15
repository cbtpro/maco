import AppKit
import SwiftUI

struct ShortcutSettingsView: View {
    @ObservedObject var settings: ShortcutSettings = .shared
    @State private var editing: ShortcutAction?
    @State private var confirmsReset = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("点击快捷键后按下新的组合，立即生效并自动保存。"))
                .font(.callout).foregroundStyle(.secondary)
            if let error = settings.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("shortcut-error")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    shortcutGroup(L10n.tr("全局快捷键"), actions: ShortcutAction.allCases.filter(\.isGlobal))
                    Text(L10n.tr("Maco 运行时在其他应用中也可使用，无需辅助功能权限。"))
                        .font(.caption).foregroundStyle(.secondary)
                    shortcutGroup(L10n.tr("应用内导航"), actions: ShortcutAction.allCases.filter { !$0.isGlobal })
                }.padding(.trailing, 4)
            }
            HStack {
                Text(L10n.tr("⌘, 打开设置；⌘Q 退出。系统快捷键保持不变。"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("恢复默认")) { confirmsReset = true }
            }
        }
        .padding(20)
        .sheet(item: $editing, onDismiss: { settings.endRecording() }) { action in
            ShortcutRecordingSheet(action: action, settings: settings) { editing = nil }
                .onDisappear { settings.endRecording() }
        }
        .confirmationDialog(L10n.tr("恢复所有默认快捷键？"), isPresented: $confirmsReset) {
            Button(L10n.tr("恢复默认")) { settings.restoreDefaults() }
            Button(L10n.tr("取消"), role: .cancel) {}
        }
    }
    private func shortcutGroup(_ title: String, actions: [ShortcutAction]) -> some View {
        GroupBox {
            VStack(spacing: 0) {
                ForEach(actions) { action in
                    HStack {
                        Text(action.title)
                        Spacer()
                        Button(settings.bindings[action]?.display ?? L10n.tr("未设置")) {
                            settings.beginRecording(action)
                            if settings.recording != nil { editing = action }
                        }
                        .font(.system(.body, design: .monospaced)).frame(width: 110)
                        .accessibilityLabel(L10n.format("修改%@快捷键", action.title))
                        .accessibilityValue(settings.bindings[action]?.display ?? L10n.tr("未设置"))
                        Button { settings.set(nil, for: action) } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary)
                            .help(L10n.tr("清除快捷键"))
                            .accessibilityLabel(L10n.format("清除%@快捷键", action.title))
                            .disabled(settings.bindings[action] == nil)
                    }.padding(.vertical, 7).padding(.horizontal, 6)
                    if action != actions.last { Divider() }
                }
            }
        } label: { Text(title).font(.headline) }
    }
}

private struct ShortcutRecordingSheet: View {
    let action: ShortcutAction
    @ObservedObject var settings: ShortcutSettings
    let close: () -> Void
    @State private var hint: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.format("设置“%@”快捷键", action.title)).font(.headline)
            Text(L10n.tr("按下 Command 或 Control 与字母／数字的组合，Esc 取消。全局快捷键至少使用两个修饰键。"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ShortcutRecorder(onKey: { event in
                if event.keyCode == 53 { close(); return }
                guard let chord = ShortcutChord.capture(event) else {
                    hint = L10n.tr("请使用 Command 或 Control，加字母或数字；可同时按 Option、Shift。")
                    return
                }
                if settings.set(chord, for: action) { close() }
            }).frame(height: 58)
            if let message = settings.error ?? hint { Text(message).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(L10n.tr("清除快捷键")) { if settings.set(nil, for: action) { close() } }
                Spacer()
                Button(L10n.tr("取消"), action: close)
            }
        }.padding(24).frame(width: 430)
    }
}

private struct ShortcutRecorder: NSViewRepresentable {
    let onKey: (NSEvent) -> Void
    func makeNSView(context: Context) -> KeyRecorderView { let view = KeyRecorderView(); view.onKey = onKey; return view }
    func updateNSView(_ view: KeyRecorderView, context: Context) { view.onKey = onKey }
    static func dismantleNSView(_ view: KeyRecorderView, coordinator: ()) { view.stop() }
}

private final class KeyRecorderView: NSView {
    var onKey: ((NSEvent) -> Void)?
    private var monitor: Any?
    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow(); stop()
        guard let window else { return }
        setAccessibilityElement(true); setAccessibilityRole(.textField)
        setAccessibilityLabel(L10n.tr("按下新的快捷键"))
        DispatchQueue.main.async { [weak self, weak window] in guard let self, let window else { return }; window.makeFirstResponder(self) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.window?.isKeyWindow == true, self.window?.firstResponder === self else { return event }
            if !event.isARepeat { self.onKey?(event) }
            return nil // Don't run menu commands (including Quit) while recording.
        }
    }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill(); NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
        NSColor.controlAccentColor.setStroke(); let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8); border.lineWidth = 2; border.stroke()
        let text = L10n.tr("按下新的快捷键") as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 16, weight: .medium), .foregroundColor: NSColor.labelColor]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: (bounds.width-size.width)/2, y: (bounds.height-size.height)/2), withAttributes: attributes)
    }
    func stop() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
    deinit { stop() }
}
