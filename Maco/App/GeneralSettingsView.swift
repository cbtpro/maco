import SwiftUI

struct MacoSettingsCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(L10n.tr("设置…")) {
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
            }.keyboardShortcut(",", modifiers: .command)
        }
    }
}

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
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 0) {
                if geometry.size.width < 820 {
                    MacoFlowLayout(spacing: 8) {
                        ForEach(MacoSettingsSection.allCases) { item in sectionButton(item) }
                    }.padding(16)
                    Divider()
                }
                HStack(alignment: .top, spacing: 0) {
                    if geometry.size.width >= 820 {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.tr("设置")).font(.title2.weight(.medium)).padding(.bottom, 18)
                            ForEach(MacoSettingsSection.allCases) { item in sectionButton(item) }
                            Spacer()
                        }.padding(20).frame(width: 188)
                        Divider()
                    }
                    selectedContent
                }
            }
        }
        .frame(minWidth: 640, idealWidth: 900, maxWidth: .infinity, minHeight: 480, idealHeight: 680, maxHeight: .infinity)
        .macoManagedWindow("MacoSettingsWorkspace", minimumSize: NSSize(width: 640, height: 480))
        .macoTheme()
    }
    private func sectionButton(_ item: MacoSettingsSection) -> some View {
        Button { selection = item.rawValue } label: {
            Label(item.title, systemImage: item.symbol)
                .font(.callout.weight(selection == item.rawValue ? .medium : .regular))
                .padding(12)
                .foregroundStyle(selection == item.rawValue ? MacoPalette.accent : MacoPalette.ink)
                .background(selection == item.rawValue ? MacoPalette.accent.opacity(0.09) : .clear,
                            in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain)
    }
    private var selectedContent: some View {
        Group {
            switch MacoSettingsSection(rawValue: selection) ?? .general {
            case .general: GeneralSettingsView()
            case .shortcuts: ShortcutSettingsView()
            case .web: WebManagementView()
            case .privacy: MacoPrivacyWorkspace()
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
                    Link(L10n.tr("隐私政策"), destination: URL(string: "https://github.com/cbtpro/maco/blob/main/docs/privacy-policy.md")!)
                        .font(.callout)
                    Text("Maco " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") +
                         " · " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))
                        .font(.caption).foregroundStyle(MacoPalette.secondary)
                }.padding(24)
            }.navigationTitle(L10n.tr("通用设置"))
        }
    }
}
