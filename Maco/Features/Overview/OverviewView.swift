import SwiftUI

struct OverviewView: View {
    @StateObject private var viewModel: OverviewViewModel

    init(provider: SystemOverviewProviding = LocalSystemOverviewProvider()) {
        _viewModel = StateObject(wrappedValue: OverviewViewModel(provider: provider))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("让你的 Mac 井然有序。"))
                        .font(.largeTitle.bold())
                    Text("Mac Organizer")
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text(L10n.tr("系统概况")).font(.title2.bold())
                    Spacer()
                    Button(L10n.tr("刷新"), action: viewModel.refresh)
                }

                Grid(alignment: .leading, horizontalSpacing: 32, verticalSpacing: 20) {
                    GridRow {
                        metric("macOS", viewModel.overview.operatingSystem, "laptopcomputer")
                        metric(L10n.tr("物理内存"), OverviewViewModel.storageString(Int64(clamping: viewModel.overview.physicalMemory)), "memorychip")
                    }
                    GridRow {
                        metric(L10n.tr("用户目录所在卷容量"), OverviewViewModel.storageString(viewModel.overview.diskCapacity), "internaldrive")
                        metric(L10n.tr("用户目录所在卷可用空间"), OverviewViewModel.storageString(viewModel.overview.diskAvailable), "externaldrive")
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))

                Label(L10n.tr("当前版本仅展示只读信息，不会扫描或清理文件。"), systemImage: "checkmark.shield")
                    .foregroundStyle(.secondary)
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func metric(_ title: String, _ value: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if DEBUG
@available(macOS 14.0, *)
#Preview("系统概览") {
    OverviewView(provider: PreviewFixtures.overview())
        .frame(width: 760, height: 520)
}
#endif
