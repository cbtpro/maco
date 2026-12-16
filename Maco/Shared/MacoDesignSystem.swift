import AppKit
import SwiftUI

enum MacoAppearance: String, CaseIterable, Identifiable {
    static let key = "maco.appearance"
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        L10n.tr(self == .system ? "跟随系统" : self == .light ? "浅色" : "深色")
    }
    var scheme: ColorScheme? { self == .system ? nil : self == .dark ? .dark : .light }
}

private struct MacoTheme: ViewModifier {
    @AppStorage(MacoAppearance.key) private var appearance = MacoAppearance.system.rawValue
    func body(content: Content) -> some View {
        content
            .preferredColorScheme((MacoAppearance(rawValue: appearance) ?? .system).scheme)
            .tint(MacoPalette.accent)
            .foregroundStyle(MacoPalette.ink)
            .buttonStyle(MacoButtonStyle())
            .groupBoxStyle(MacoGroupBoxStyle())
            .background(MacoPalette.canvas)
    }
}

struct MacoButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var controlSize
    var prominent = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: controlSize == .small || controlSize == .mini ? 12 : 13, weight: .medium))
            .padding(.horizontal, controlSize == .small || controlSize == .mini ? 10 : 14)
            .padding(.vertical, controlSize == .small || controlSize == .mini ? 6 : 9)
            .foregroundStyle(prominent ? MacoPalette.selectedInk : configuration.role == .destructive ? MacoPalette.danger : MacoPalette.ink)
            .background(prominent ? (configuration.role == .destructive ? MacoPalette.danger : MacoPalette.selected) : MacoPalette.surface,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(prominent ? .clear : MacoPalette.border, lineWidth: 1))
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 10))
    }
}

private struct MacoCardSurface: ViewModifier {
    let padding: CGFloat
    func body(content: Content) -> some View {
        content.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MacoPalette.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(MacoPalette.border, lineWidth: 1))
    }
}

extension View {
    func macoTheme() -> some View { modifier(MacoTheme()) }
    func macoCard(padding: CGFloat = 20) -> some View { modifier(MacoCardSurface(padding: padding)) }
    func macoTable() -> some View {
        scrollContentBackground(.hidden)
            .background(MacoPalette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(MacoPalette.border, lineWidth: 1))
    }
    func macoPage() -> some View {
        padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(MacoPalette.canvas)
    }
}

struct MacoPageHeader<Actions: View>: View {
    let title: String
    var subtitle: String = ""
    @ViewBuilder var actions: () -> Actions
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 20) { heading.frame(minWidth: 240); Spacer(minLength: 12); actions().fixedSize(horizontal: true, vertical: false) }
            VStack(alignment: .leading, spacing: 12) { heading; actions() }
        }.padding(.bottom, 4)
    }
    private var heading: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L10n.tr(title)).font(.system(size: 29, weight: .medium, design: .rounded))
            if !subtitle.isEmpty {
                Text(L10n.tr(subtitle)).font(.callout).foregroundStyle(MacoPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension MacoPageHeader where Actions == EmptyView {
    init(_ title: String, subtitle: String = "") {
        self.title = title; self.subtitle = subtitle; self.actions = { EmptyView() }
    }
}

struct MacoStatusBadge: View {
    let title: String
    var color: Color = MacoPalette.success
    var symbol: String? = nil
    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(title).lineLimit(2)
        }
        .font(.system(size: 11, weight: .medium))
        .padding(.horizontal, 9).padding(.vertical, 5)
        .foregroundStyle(color).background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
    }
}

struct MacoMetricCard: View {
    let title: String
    let value: String
    var detail: String = ""
    var symbol: String = ""
    var color: Color = MacoPalette.accent
    var fraction: Double? = nil
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            HStack {
                Text(L10n.tr(title)).font(.callout).foregroundStyle(MacoPalette.secondary)
                Spacer(minLength: 0)
                if !symbol.isEmpty { Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true) }
            }
            Text(value).font(.system(size: compact ? 26 : 34, weight: .regular, design: .rounded))
                .monospacedDigit().textSelection(.enabled).lineLimit(1).minimumScaleFactor(0.65)
            if let fraction {
                ProgressView(value: min(1, max(0, fraction))).tint(color)
            }
            if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(MacoPalette.secondary).fixedSize(horizontal: false, vertical: true) }
        }.macoCard(padding: compact ? 16 : 20)
    }
}

struct MacoEmptyState: View {
    let title: String
    var detail: String = ""
    var symbol = "tray"
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 28, weight: .light)).foregroundStyle(MacoPalette.secondary)
            Text(L10n.tr(title)).font(.headline)
            if !detail.isEmpty { Text(L10n.tr(detail)).font(.callout).foregroundStyle(MacoPalette.secondary).multilineTextAlignment(.center) }
        }.padding(28).frame(maxWidth: .infinity)
    }
}

/// The same surface hierarchy is used by inspectors, task results and settings.
struct MacoGroupBoxStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            configuration.label.font(.headline)
            configuration.content.frame(maxWidth: .infinity, alignment: .leading)
        }.macoCard(padding: 16)
    }
}

struct MacoSheetHeader: View {
    let title: String
    var subtitle = ""
    var symbol: String? = nil
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let symbol {
                Image(systemName: symbol).font(.title2).foregroundStyle(MacoPalette.accent)
                    .frame(width: 42, height: 42).background(MacoPalette.soft, in: RoundedRectangle(cornerRadius: 12))
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(L10n.tr(title)).font(.system(size: 23, weight: .medium))
                if !subtitle.isEmpty {
                    Text(L10n.tr(subtitle)).font(.callout).foregroundStyle(MacoPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }.padding(.bottom, 4)
    }
}

struct MacoNotice: View {
    let text: String
    var color: Color = MacoPalette.accent
    var symbol = "info.circle"
    var body: some View {
        Label { Text(L10n.tr(text)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
        icon: { Image(systemName: symbol).accessibilityHidden(true) }
            .font(.callout).foregroundStyle(color).padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct MacoInspectorRow<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(L10n.tr(title)).foregroundStyle(MacoPalette.secondary).frame(width: 118, alignment: .leading)
                content().frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr(title)).foregroundStyle(MacoPalette.secondary)
                content().frame(maxWidth: .infinity, alignment: .leading)
            }
        }.font(.callout)
    }
}

/// Preserve each control's readable size and wrap whole controls when the window narrows.
struct MacoFlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrangement(width: bounds.width, subviews: subviews)
        for (index, frame) in layout.frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
    private func arrangement(width: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let limit = width.flatMap { $0.isFinite ? max(1, $0) : nil } ?? .greatestFiniteMagnitude
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, usedWidth: CGFloat = 0
        var frames: [CGRect] = []
        for view in subviews {
            let ideal = view.sizeThatFits(.unspecified)
            let size = view.sizeThatFits(ProposedViewSize(width: min(ideal.width, limit), height: nil))
            if x > 0 && x + size.width > limit { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: usedWidth, height: y + rowHeight), frames)
    }
}

struct MacoAdaptiveToolbar<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { leading().fixedSize(); Spacer(minLength: 12); trailing().fixedSize() }
            VStack(alignment: .leading, spacing: 10) {
                leading()
                trailing()
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension View {
    func macoSheet() -> some View { padding(24).macoTheme() }
    func macoInspectorFooter() -> some View {
        padding(.top, 14).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(MacoPalette.border).frame(height: 1) }
    }
}

private struct MacoViewportKey: EnvironmentKey {
    static let defaultValue = CGSize(width: 1024, height: 740)
}
extension EnvironmentValues {
    var macoViewport: CGSize {
        get { self[MacoViewportKey.self] }
        set { self[MacoViewportKey.self] = newValue }
    }
}
