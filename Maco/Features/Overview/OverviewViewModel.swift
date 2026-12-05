import Foundation

@MainActor
final class OverviewViewModel: ObservableObject {
    @Published private(set) var overview: SystemOverview
    private let provider: SystemOverviewProviding

    init(provider: SystemOverviewProviding = LocalSystemOverviewProvider()) {
        self.provider = provider
        self.overview = provider.fetch()
    }

    func refresh() {
        overview = provider.fetch()
    }

    static func storageString(_ bytes: Int64?) -> String {
        guard let bytes, bytes >= 0 else { return L10n.tr("不可用") }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
