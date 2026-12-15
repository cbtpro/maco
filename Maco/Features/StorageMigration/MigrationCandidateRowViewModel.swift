import Foundation

/// Read-only presentation of a discovered model. Views do not interpret migration profiles or states.
struct MigrationCandidateRowViewModel: Identifiable, Equatable {
    let id: String
    let name: String
    let detail: String
    let applicationName: String
    let sourcePath: String
    let resolvedPath: String
    let capacityText: String
    let capacityStatus: String
    let capacityHelp: String
    let capacitySortValue: Int64
    let statusText: String
    let statusSymbol: String
    let canMigrate: Bool
    let canClearCache: Bool

    init(_ candidate: MigrationCandidate, capacity: MigrationCapacityState? = nil) {
        id = candidate.id
        name = candidate.title
        detail = L10n.tr(candidate.profile.detailKey)
        applicationName = candidate.application.name
        sourcePath = candidate.sourcePath
        resolvedPath = candidate.resolvedDataPath
        canMigrate = candidate.state == .ready
        canClearCache = canMigrate && candidate.profile.rebuildableCachePaths != nil
        let state = capacity ?? MigrationCapacityState(phase: candidate.estimateIsPartial || candidate.estimatedBytes == nil ? "等待统计" : "已更新")
        let bytes = state.value(for: candidate)
        let complete = state.snapshot?.path == candidate.resolvedDataPath || (!candidate.estimateIsPartial && candidate.estimatedBytes != nil && capacity == nil)
        capacityText = bytes.map { (complete ? "" : "≥ ") + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? (candidate.state == .unavailable ? "—" : L10n.tr("等待统计"))
        capacitySortValue = complete ? (bytes ?? -1) : -1
        capacityStatus = L10n.tr(state.phase)
        var help = L10n.tr("逻辑容量不等于可释放空间；外置空间需求以迁移方案为准。")
        if !complete { help += "\n" + L10n.tr("当前数值是已发现容量的下限，完整统计仍在进行。") }
        if let snapshot = state.snapshot { help += "\n" + snapshot.date.formatted(date: .numeric, time: .standard) }
        if state.files > 0 { help += "\n" + L10n.format("已统计 %d 个文件", state.files) }
        if let error = state.error { help += "\n" + error }
        capacityHelp = help
        switch candidate.state {
        case .ready:
            statusText = L10n.tr("可迁移"); statusSymbol = "internaldrive"
        case .external:
            statusText = L10n.tr("已在外置磁盘"); statusSymbol = "externaldrive"
        case .linked:
            statusText = L10n.tr("已使用路径链接"); statusSymbol = "link"
        case .unavailable:
            statusText = L10n.tr("数据位置暂不可用"); statusSymbol = "exclamationmark.triangle"
        }
    }

    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || [name, applicationName, sourcePath, resolvedPath, statusText]
            .contains { $0.localizedStandardContains(query) }
    }
}
