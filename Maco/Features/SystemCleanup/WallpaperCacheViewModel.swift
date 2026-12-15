import AppKit
import Foundation

@MainActor
final class WallpaperCacheViewModel: ObservableObject {
    @Published private(set) var rows: [WallpaperCacheSummary] = []
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    @Published private(set) var copiedID: String?
    private let fetch: () async throws -> [WallpaperCacheSummary]
    var bytes: Int64 { rows.reduce(0) { $0 + $1.bytes } }
    var files: Int { rows.reduce(0) { $0 + $1.files } }
    var hasUnreadable: Bool { rows.contains { $0.state == .unreadable } }

    init(fetch: (() async throws -> [WallpaperCacheSummary])? = nil) {
        self.fetch = fetch ?? { try await MigrationApplicationController().wallpaperCaches() }
    }
    func refresh() async {
        guard !isLoading else { return }
        isLoading = true; error = nil
        defer { isLoading = false }
        do {
            let values = try await fetch()
            guard !Task.isCancelled else { return }
            rows = values
            OperationLog.shared.write("wallpaper.scan.completed", fields: ["logicalBytes": bytes, "files": files, "unreadable": hasUnreadable])
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
            OperationLog.shared.write("wallpaper.scan.failed", fields: ["message": error.localizedDescription])
        }
    }
    func copy(_ row: WallpaperCacheSummary) {
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(WallpaperCacheCatalog.command(for: [row.location]), forType: .string) { copiedID = row.id }
        OperationLog.shared.write("wallpaper.command_copied", fields: ["source": row.location.path])
    }
    func reveal(_ row: WallpaperCacheSummary) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.location.path, isDirectory: true)])
    }
}
