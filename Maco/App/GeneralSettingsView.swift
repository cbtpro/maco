import SwiftUI

private enum MacoSettingsSection: String, CaseIterable, Identifiable {
    case general, shortcuts, web, privacy
    var id: String { rawValue }
    var title: String {
        L10n.tr(self == .general ? "通用设置" : self == .shortcuts ? "快捷键" : self == .web ? "Web 管理" : "隐私与安全")
    }
    var symbol: String {
        self == .general ? "gearshape" : self == .shortcuts ? "keyboard" : self == .web ? "network" : "lock.shield"
    }
}

struct MacoSettingsView: View {
    @SceneStorage("maco.settings.section") private var selection = MacoSettingsSection.general.rawValue
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("设置")).font(.title2.weight(.medium)).padding(.bottom, 18)
                ForEach(MacoSettingsSection.allCases) { item in
                    Button { selection = item.rawValue } label: {
                        Label(item.title, systemImage: item.symbol)
                            .font(.callout.weight(selection == item.rawValue ? .medium : .regular))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                            .foregroundStyle(selection == item.rawValue ? MacoPalette.accent : MacoPalette.ink)
                            .background(selection == item.rawValue ? MacoPalette.accent.opacity(0.09) : .clear,
                                        in: RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain)
                }
                Spacer()
            }.padding(20).frame(width: 205)
            Divider()
            Group {
                switch MacoSettingsSection(rawValue: selection) ?? .general {
                case .general: GeneralSettingsView()
                case .shortcuts: ShortcutSettingsView()
                case .web: WebManagementView()
                case .privacy: MacoPrivacyWorkspace()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.frame(width: 870, height: 650).macoTheme()
    }
}

struct GeneralSettingsView: View {
    @State private var language = AppLanguage.selected()
    @AppStorage(MacoAppearance.key) private var appearance = MacoAppearance.system.rawValue
    @AppStorage(ComponentDebugSettings.key) private var componentDebugEnabled = ComponentDebugSettings.defaultEnabled
    var body: some View {
        DebugComponentBoundary("GeneralSettingsView") {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    MacoPageHeader("通用设置")
                    VStack(alignment: .leading, spacing: 20) {
                        LaunchAtLoginSettings()
                        Divider()
                        HStack {
                            VStack(alignment: .leading, spacing: 7) {
                                Text(L10n.tr("外观")).font(.headline)
                                Text(L10n.tr("立即生效，所有窗口使用同一外观。")).font(.caption).foregroundStyle(MacoPalette.secondary)
                            }
                            Spacer(minLength: 16)
                            Picker(L10n.tr("外观"), selection: $appearance) {
                                ForEach(MacoAppearance.allCases) { Text($0.title).tag($0.rawValue) }
                            }.labelsHidden().pickerStyle(.segmented).frame(width: 240)
                        }
                        Divider()
                        HStack {
                            Text(L10n.tr("应用语言")).font(.headline)
                            Spacer()
                            Picker(L10n.tr("应用语言"), selection: $language) {
                                ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
                            }.labelsHidden().frame(width: 220).onChange(of: language) { $0.apply() }
                        }
                        Text(L10n.tr("语言更改将在重新启动 Maco 后生效。")).font(.caption).foregroundStyle(MacoPalette.secondary)
                    }.macoCard()
                    #if DEBUG || MACO_TEST_HOST
                    VStack(alignment: .leading, spacing: 12) {
                        Text(L10n.tr("开发调试")).font(.headline)
                        Toggle(L10n.tr("显示组件名称"), isOn: $componentDebugEnabled)
                        Text(L10n.tr("在组件右上角显示名称，方便定位界面问题。")).font(.caption).foregroundStyle(MacoPalette.secondary)
                    }.macoCard()
                    #endif
                    Text("Maco " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") +
                         " · " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))
                        .font(.caption).foregroundStyle(MacoPalette.secondary)
                }.padding(24)
            }.navigationTitle(L10n.tr("通用设置"))
        }
    }
}
