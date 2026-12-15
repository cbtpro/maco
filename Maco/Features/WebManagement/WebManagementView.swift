import ServiceManagement
import SwiftUI

struct WebManagementView: View {
    @StateObject private var model = WebManagementViewModel()
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                MacoPageHeader("Web 管理", subtitle: "通过浏览器管理 Maco，并向 AI 分享有权限范围和有效期的技能地址。")
                Group {
                    VStack(alignment: .leading, spacing: 14) {
                        Toggle(L10n.tr("开启 Web 后台服务"), isOn: Binding(get: { model.status?.enabled == true }, set: { value in Task { await model.configure(enabled: value, allowLAN: model.status?.allowLAN == true) } }))
                        Toggle(L10n.tr("允许局域网 IP 访问"), isOn: Binding(get: { model.status?.allowLAN == true }, set: { value in Task { await model.configure(enabled: model.status?.enabled == true, allowLAN: value) } }))
                        Text(L10n.tr("默认监听 127.0.0.1；管理员会话只允许本机。局域网 HTTP 明文传输令牌，敏感访问请使用 SSH 加密隧道。"))
                            .font(.caption).foregroundStyle(MacoPalette.warning)
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(MacoPalette.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        Divider()
                        HStack {
                            Label(L10n.tr(model.status?.listening == true ? "正在监听" : "服务未运行"), systemImage: model.status?.listening == true ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(model.status?.listening == true ? .green : .secondary)
                            Spacer()
                            Button(L10n.tr("打开 Web 管理")) { Task { await model.open() } }
                                .buttonStyle(MacoButtonStyle(prominent: true)).disabled(model.status?.listening != true)
                        }
                        ForEach(model.status?.addresses ?? [], id: \.self) { address in Text(address).font(.system(.callout, design: .monospaced)).textSelection(.enabled) }
                    }.macoCard()
                }
                Text(L10n.tr("网页中的 AI 技能页可创建、复制和撤销访问令牌。系统监控和定时任务在退出 Maco 后继续运行；迁移、恢复和清理使用原生引擎，请保持 Maco 打开。"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let error = model.error ?? model.status?.error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled) }
                Button(L10n.tr("打开登录项设置")) { SMAppService.openSystemSettingsLoginItems() }
            }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(model.busy)
        .task { await model.observe() }
    }
}
