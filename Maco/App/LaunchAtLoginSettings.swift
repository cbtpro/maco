import SwiftUI

struct LaunchAtLoginSettings: View {
    @ObservedObject private var controller: LaunchAtLoginController

    init(controller: LaunchAtLoginController? = nil) {
        self.controller = controller ?? .shared
    }

    var body: some View {
        DebugComponentBoundary("LaunchAtLoginSettings") {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(L10n.tr("开机启动"), isOn: Binding(
                    get: { controller.isRegistered },
                    set: { controller.setEnabled($0) }
                ))
                .toggleStyle(.checkbox)
                Text(L10n.tr("登录 Mac 时自动启动 Maco。"))
                    .font(.caption).foregroundStyle(.secondary)
                if controller.requiresApproval {
                    Text(L10n.tr("已添加登录项，请在系统设置中允许 Maco 开机启动。"))
                        .font(.caption).foregroundStyle(.secondary)
                    Button(L10n.tr("打开登录项设置")) { controller.openSettings() }
                }
                if let error = controller.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .onAppear { controller.refresh() }
        }
    }
}
