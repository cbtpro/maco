import AppKit
import Foundation

@MainActor
final class OperationLogViewModel: ObservableObject {
    @Published private(set) var entries: [OperationLogEntry] = []
    @Published private(set) var isLoading = false
    @Published private(set) var truncated = false
    @Published private(set) var issues: [String] = []
    @Published private(set) var updatedAt: Date?
    @Published private(set) var copied = false
    @Published var query = "" { didSet { selectVisibleRow() } }
    @Published var event = "" { didSet { selectVisibleRow() } }
    @Published var level: OperationLogLevel? { didSet { selectVisibleRow() } }
    @Published var automatic = true
    @Published var selectedID: String? { didSet { copied = false } }
    @Published var sortOrder = [KeyPathComparator(\OperationLogEntry.sortDate, order: .reverse)]
    let url: URL
    private let reader: OperationLogReading

    init(url: URL = OperationLog.shared.url, reader: OperationLogReading? = nil) {
        self.url = url; self.reader = reader ?? OperationLogReader(url: url)
    }
    var events: [String] { Array(Set(entries.map(\.event) + (event.isEmpty ? [] : [event]))).sorted() }
    var rows: [OperationLogEntry] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter {
            (event.isEmpty || $0.event == event) && (level == nil || $0.level == level) &&
                (query.isEmpty || $0.raw.localizedStandardContains(query))
        }.sorted(using: sortOrder)
    }
    var selected: OperationLogEntry? { rows.first { $0.id == selectedID } }

    private func selectVisibleRow() {
        if selectedID == nil || !rows.contains(where: { $0.id == selectedID }) { selectedID = rows.first?.id }
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let reader = reader
            let result = try await Task.detached(priority: .utility) { try reader.read() }.value
            guard !Task.isCancelled else { return }
            entries = result.entries; truncated = result.truncated; issues = result.issues; updatedAt = Date()
            selectVisibleRow()
        } catch { if !Task.isCancelled { issues = [error.localizedDescription] } }
    }

    func observe() async {
        await refresh()
        while !Task.isCancelled {
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            if automatic { await refresh() }
        }
    }
    func copySelected() {
        guard let selected else { return }
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(selected.raw, forType: .string)
    }
    func revealFile() { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func resetFilters() { query = ""; event = ""; level = nil }
}
