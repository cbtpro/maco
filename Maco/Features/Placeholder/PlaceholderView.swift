import SwiftUI

struct PlaceholderView: View {
    let section: AppSection

    var body: some View {
        DebugComponentBoundary("PlaceholderView") {
            VStack(spacing: 12) {
                Image(systemName: section.symbol)
                    .font(.system(size: 42))
                    .foregroundStyle(.secondary)
                Text(section.title)
                    .font(.title.bold())
                Text(L10n.tr("此模块尚未实现。"))
                    .foregroundStyle(.secondary)
                if section == .cleanup {
                    Text(L10n.tr("未来的清理功能需支持预览、风险分级、排除规则、确认和可恢复机制。"))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

#if DEBUG
@available(macOS 14.0, *)
#Preview("系统清理") {
    PlaceholderView(section: .cleanup)
        .frame(width: 680, height: 480)
}
#endif
