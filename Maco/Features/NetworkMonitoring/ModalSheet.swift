import SwiftUI

/// Reusable modal sheet container.
///
/// Provides a title bar (with close button), scrollable content area (min/max height),
/// and bottom button bar. Two initializers:
///
/// - Default: Cancel + Save buttons, pass `onSave` and `saveDisabled`.
/// - Custom: Provide any buttons via `@ViewBuilder`.
struct ModalSheet<Content: View, Buttons: View>: View {
    let title: String
    let modalWidth: CGFloat
    let modalButtons: Buttons
    let modalContent: Content

    @Environment(\.dismiss) private var dismiss

    // Internal: default button configuration
    private struct DefaultButtons {
        let saveDisabled: Bool
        let onSave: () -> Void
    }
    private let _defaultButtons: DefaultButtons?

    // MARK: - Default Buttons (Cancel + Save)

    init(
        title: String,
        width: CGFloat = 520,
        saveDisabled: Bool = false,
        onSave: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) where Buttons == EmptyView {
        self.title = title
        self.modalWidth = width
        self.modalContent = content()
        self.modalButtons = EmptyView()
        _defaultButtons = DefaultButtons(
            saveDisabled: saveDisabled,
            onSave: onSave
        )
    }

    // MARK: - Custom Buttons

    init(
        title: String,
        width: CGFloat = 520,
        @ViewBuilder buttons: () -> Buttons,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.modalWidth = width
        self.modalContent = content()
        self.modalButtons = buttons()
        _defaultButtons = nil
    }

    var body: some View {
        DebugComponentBoundary("ModalSheet") {
            VStack(spacing: 0) {
                // Title bar
                HStack {
                    Text(title)
                        .font(.system(size: 23, weight: .medium))
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 12)

                Divider()

                // Scrollable content
                ScrollView {
                    modalContent
                        .frame(maxWidth: .infinity)
                        .padding(24)
                }
                .frame(minHeight: 240, maxHeight: 600)

                Divider()

                // Bottom buttons
                Group {
                    if let defaults = _defaultButtons {
                        HStack {
                            Button(L10n.tr("取消")) { dismiss() }
                                .keyboardShortcut(.cancelAction)

                            Spacer()

                            Button(L10n.tr("保存")) {
                                defaults.onSave()
                                dismiss()
                            }
                            .keyboardShortcut(.defaultAction)
                            .disabled(defaults.saveDisabled).buttonStyle(MacoButtonStyle(prominent: true))
                        }
                    } else {
                        modalButtons
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
            }
            .frame(width: modalWidth).macoTheme()
        }
    }
}
