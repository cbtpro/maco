import SwiftUI

enum ComponentDebugSettings {
    static let key = "developer.componentInspector.enabled"
    #if (DEBUG || MACO_TEST_HOST) && !MACO_WIDGET
    static let available = true
    #if MACO_TEST_HOST
    static let defaultEnabled = false
    #else
    static let defaultEnabled = true
    #endif
    #else
    static let available = false
    static let defaultEnabled = false
    #endif
}

private struct ComponentDebugDepthKey: EnvironmentKey {
    static let defaultValue = 0
}

private extension EnvironmentValues {
    var componentDebugDepth: Int {
        get { self[ComponentDebugDepthKey.self] }
        set { self[ComponentDebugDepthKey.self] = newValue }
    }
}

/// Development-only component names. The overlay never intercepts input or opens a window.
struct DebugComponentBoundary<Content: View>: View {
    let content: Content
    let name: String
    #if (DEBUG || MACO_TEST_HOST) && !MACO_WIDGET
    @Environment(\.componentDebugDepth) private var depth
    @AppStorage(ComponentDebugSettings.key) private var enabled = ComponentDebugSettings.defaultEnabled
    #endif

    init(_ name: String, detail: String? = nil, @ViewBuilder content: () -> Content) {
        self.name = name
        self.content = content()
    }

    var body: some View {
        #if (DEBUG || MACO_TEST_HOST) && !MACO_WIDGET
        content.environment(\.componentDebugDepth, depth + 1)
            .overlay(alignment: .topTrailing) {
                if enabled {
                    GeometryReader { geometry in
                        Text(name)
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.purple.opacity(0.8))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 3)
                            .background(Color(nsColor: .windowBackgroundColor).opacity(0.8))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.horizontal, 2)
                            .offset(y: 2 + min(CGFloat(depth) * 14, max(0, geometry.size.height - 16)))
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        #else
        content
        #endif
    }
}

extension View {
    func debugComponent(_ name: String, detail: String? = nil) -> some View {
        DebugComponentBoundary(name, detail: detail) { self }
    }
}
