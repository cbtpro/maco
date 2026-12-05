import SwiftUI

struct GeneralSettingsView: View {
    @State private var language = AppLanguage.selected()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            LaunchAtLoginSettings()
            Divider()
            Form {
                Picker(L10n.tr("应用语言"), selection: $language) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.title).tag(language)
                    }
                }
                .onChange(of: language) { $0.apply() }
            }
            Text(L10n.tr("语言更改将在重新启动 Maco 后生效。"))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(width: 420)
        .navigationTitle(L10n.tr("通用设置"))
    }
}
