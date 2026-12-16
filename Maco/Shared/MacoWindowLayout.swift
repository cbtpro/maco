import AppKit
import SwiftUI

/// Work in AppKit screen coordinates, including displays left of or below the main screen.
enum MacoWindowGeometry {
    static func fitted(_ frame: NSRect, to visible: NSRect, centered: Bool) -> NSRect {
        guard visible.width > 0, visible.height > 0 else { return frame }
        let size = NSSize(width: min(max(1, frame.width), visible.width),
                          height: min(max(1, frame.height), visible.height))
        let origin = centered ? NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
            : NSPoint(x: min(max(frame.minX, visible.minX), visible.maxX - size.width),
                      y: min(max(frame.minY, visible.minY), visible.maxY - size.height))
        return NSRect(origin: origin, size: size)
    }

    static func screenIndex(for frame: NSRect, visibleFrames: [NSRect]) -> Int? {
        visibleFrames.indices.filter { frame.intersects(visibleFrames[$0]) }.max {
            let left = frame.intersection(visibleFrames[$0])
            let right = frame.intersection(visibleFrames[$1])
            return left.width * left.height < right.width * right.height
        }
    }
}

@MainActor
enum MacoWindowLayout {
    static func configure(_ window: NSWindow, autosaveName: String, minimumContentSize: NSSize) {
        // Apply the same bounds to SwiftUI scenes and AppKit-owned task windows.
        window.styleMask.insert(.resizable)
        window.contentMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        window.contentMinSize = minimumContentSize
        guard !window.styleMask.contains(.fullScreen) else {
            window.setFrameAutosaveName(autosaveName)
            return
        }
        let restored = window.setFrameUsingName(autosaveName)
        let screens = NSScreen.screens
        let matched = restored ? MacoWindowGeometry.screenIndex(for: window.frame, visibleFrames: screens.map(\.visibleFrame)) : nil
        let anchor = NSApp.keyWindow.flatMap { $0 === window ? nil : $0.screen }
        let screen = matched.map { screens[$0] } ?? anchor ?? screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? window.screen ?? NSScreen.main
        if let screen {
            window.setFrame(MacoWindowGeometry.fitted(window.frame, to: screen.visibleFrame,
                centered: !restored || matched == nil), display: false)
        }
        window.setFrameAutosaveName(autosaveName)
    }

    static func recoverIfNeeded(_ window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen), !window.inLiveResize, !window.isMiniaturized else { return }
        let screens = NSScreen.screens
        let index = MacoWindowGeometry.screenIndex(for: window.frame, visibleFrames: screens.map(\.visibleFrame))
        guard let screen = index.map({ screens[$0] }) ?? NSScreen.main else { return }
        let frame = MacoWindowGeometry.fitted(window.frame, to: screen.visibleFrame, centered: index == nil)
        if !NSEqualRects(frame, window.frame) { window.setFrame(frame, display: true) }
    }
}

private struct MacoManagedWindow: NSViewRepresentable {
    let autosaveName: String
    let minimumContentSize: NSSize
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> Attachment {
        let view = Attachment()
        let coordinator = context.coordinator
        view.attached = { [weak coordinator] window in
            coordinator?.attach(window, name: autosaveName, minimum: minimumContentSize)
        }
        return view
    }
    func updateNSView(_ nsView: Attachment, context: Context) {}
    final class Attachment: NSView {
        var attached: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                self.attached?(window)
            }
        }
    }
    @MainActor final class Coordinator {
        private weak var window: NSWindow?
        private var observers: [NSObjectProtocol] = []
        func attach(_ window: NSWindow, name: String, minimum: NSSize) {
            guard self.window !== window else { return }
            observers.forEach(NotificationCenter.default.removeObserver)
            self.window = window
            MacoWindowLayout.configure(window, autosaveName: name, minimumContentSize: minimum)
            observers = [NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                object: nil, queue: .main) { [weak window] _ in
                    Task { @MainActor in if let window, window.isVisible { MacoWindowLayout.recoverIfNeeded(window) } }
                }, NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification,
                object: window, queue: .main) { [weak window] _ in
                    Task { @MainActor in if let window { MacoWindowLayout.recoverIfNeeded(window) } }
                }]
        }
        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}

extension View {
    func macoManagedWindow(_ name: String, minimumSize: NSSize) -> some View {
        background(MacoManagedWindow(autosaveName: name, minimumContentSize: minimumSize).frame(width: 0, height: 0))
    }
}
