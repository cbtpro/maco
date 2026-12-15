import AppKit
import SwiftUI

struct CalendarAuthorizationButton: View {
    @ObservedObject var model: CalendarViewModel

    var body: some View {
        DebugComponentBoundary("CalendarAuthorizationButton") {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    NSApplication.shared.activate(ignoringOtherApps: true)
                    Task { await model.requestAccess() }
                } label: {
                    HStack(spacing: 6) {
                        if model.isRequestingAccess { ProgressView().controlSize(.small) }
                        Text(L10n.tr(model.isRequestingAccess ? "正在请求授权…" : "授权访问日历"))
                    }
                }
                .disabled(model.isRequestingAccess)
                if model.isRequestingAccess {
                    Text(L10n.tr("请在系统授权弹窗中选择允许。")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
