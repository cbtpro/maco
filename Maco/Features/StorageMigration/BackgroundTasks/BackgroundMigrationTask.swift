import Foundation

/// Presentation data only; never resolves bookmarks or performs a migration operation.
struct BackgroundMigrationTask: Identifiable {
    let record: MigrationRecord
    let progress: MigrationWorkProgress?
    let updatedAt: Date?
    private(set) var live: Bool
    var id: UUID { record.id }
    var title: String { record.request.profile == .generic ? record.request.application.name : L10n.tr(record.request.profile.titleKey) }
    var state: String {
        if record.isPaused == true { return L10n.tr("已暂停") }
        if record.phase == .completed && !record.originalRemoved { return L10n.tr("迁移已验证，内置清理未完成") }
        if record.phase.isFinished || record.phase == .recoveryRequired || record.phase == .restoreRecoveryRequired { return record.phase.title }
        return L10n.tr(live ? "运行中" : "实时进度暂未更新")
    }
    var status: TaskProgressStatus {
        if record.isPaused == true { return .paused }
        if record.phase == .rolledBack || record.phase == .recoveryRequired || record.phase == .restoreRecoveryRequired { return .failed }
        if record.phase.isFinished { return record.originalRemoved || record.phase == .restored ? .completed : .confirmation }
        return live && progress?.waitingForResources != true ? .active : .waiting
    }
    func unavailable() -> Self { var copy = self; copy.live = false; return copy }
    var method: String { L10n.tr(record.request.transferMethod.titleKey) }
    var size: String { record.sourceBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—" }

    init(record: MigrationRecord, entries: [OperationLogEntry], now: Date, processAlive: (Int) -> Bool) {
        self.record = record
        let events: [(OperationLogEntry, [String: Any])] = entries.compactMap { entry in
            guard let data = entry.raw.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (object["id"] as? String)?.uppercased() == record.id.uuidString else { return nil }
            return (entry, object)
        }.sorted { $0.0.sortDate > $1.0.sortDate }
        updatedAt = events.first?.0.timestamp
        let latest = events.first { $0.0.event == "progress" }
        var value = record.workProgress
        if !record.phase.isFinished, let (entry, fields) = latest,
           let date = entry.timestamp, date >= record.createdAt,
           let index = (fields["index"] as? NSNumber)?.intValue,
           index >= (value?.stageIndex ?? 0) {
            if value?.stageIndex != index {
                value?.totalBytes = nil; value?.totalFiles = nil
            }
            if value == nil { value = .init(stage: fields["stage"] as? String ?? record.phase.title) }
            value?.stage = fields["stage"] as? String ?? record.phase.title
            value?.stageIndex = index
            value?.completedBytes = max(0, (fields["bytes"] as? NSNumber)?.int64Value ?? 0)
            value?.completedFiles = max(0, (fields["files"] as? NSNumber)?.intValue ?? 0)
            let fraction = (fields["overall"] as? NSNumber)?.doubleValue
            value?.overallFraction = fraction.flatMap { $0.isFinite && $0 >= 0 ? min(1, $0) : nil }
            value?.waitingForResources = fields["waiting"] as? Bool ?? false
        }
        progress = value
        if let event = latest?.0, let date = event.timestamp, let pid = event.pid {
            live = !record.phase.isFinished && now.timeIntervalSince(date) >= -5 && now.timeIntervalSince(date) <= 15 && processAlive(pid)
        } else { live = false }
    }
}
