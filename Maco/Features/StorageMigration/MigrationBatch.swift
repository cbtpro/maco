import SwiftUI

struct MigrationBatchItem: Codable, Equatable, Identifiable {
    enum State: String, Codable {
        case pending, checking, ready, running, completed, attention, failed, cancelled, interrupted
        var title: String {
            switch self {
            case .pending: return L10n.tr("待执行")
            case .checking: return L10n.tr("检查方案")
            case .ready: return L10n.tr("方案已就绪")
            case .running: return L10n.tr("执行中")
            case .completed: return L10n.tr("已完成")
            case .attention: return L10n.tr("等待处理")
            case .failed: return L10n.tr("失败")
            case .cancelled: return L10n.tr("已取消")
            case .interrupted: return L10n.tr("已中断")
            }
        }
        var symbol: String {
            switch self {
            case .completed: return "checkmark.circle.fill"
            case .failed, .attention, .interrupted: return "exclamationmark.circle.fill"
            case .running, .checking: return "arrow.triangle.2.circlepath"
            case .cancelled: return "stop.circle"
            default: return "circle"
            }
        }
    }
    let id: String
    let title: String
    let source: String
    var state: State = .pending
    var message: String?
    var recordID: UUID?
    var logicalBytes: Int64?
    var capacityEstimated: Bool?

    mutating func finish(_ record: MigrationRecord) {
        recordID = record.id
        if record.phase == .completed && record.originalRemoved {
            state = .completed; message = nil
        } else {
            state = .attention
            message = record.message ?? L10n.tr(record.phase == .vendorBackupReady
                ? "Docker 备份已就绪，请在官方设置完成迁移；后续项目尚未执行。"
                : "当前项目仍需验证应用或处理原件清理，后续项目尚未执行。")
        }
    }
}

enum MigrationBatchPhase: String, Codable { case checking, prepared, migrating, finished }

/// Only queue metadata is persisted here. Exact resume checkpoints remain in the transaction journal.
struct MigrationBatchSnapshot: Codable {
    var version = 1
    var phase: MigrationBatchPhase
    var items: [MigrationBatchItem]
    func recovered() -> Self {
        var value = self
        if phase != .finished {
            value.phase = .finished
            for index in value.items.indices {
                switch value.items[index].state {
                case .running, .checking:
                    value.items[index].state = .interrupted
                    value.items[index].message = L10n.tr("上次操作已中断。已有事务请从记录与恢复继续；待执行项目需重新检查方案。")
                case .ready: value.items[index].state = .pending
                default: break
                }
            }
        }
        return value
    }
    static func knownBytes(_ values: [Int64?]) -> Int64 {
        values.compactMap { $0 }.reduce(0) { total, value in
            let result = total.addingReportingOverflow(max(0, value))
            return result.overflow ? Int64.max : result.partialValue
        }
    }
    static func fraction(items: [MigrationBatchItem], phase: MigrationBatchPhase, current: Double?) -> Double {
        guard !items.isEmpty else { return 0 }
        let checked = phase == .checking || phase == .prepared
        let completed = items.filter { checked ? $0.state == .ready : $0.state == .completed }.count
        let active = items.contains { checked ? $0.state == .checking : $0.state == .running }
        let partial = active ? min(0.99, max(0, current ?? 0)) : 0
        return min(1, (Double(completed) + partial) / Double(items.count))
    }
}

struct MigrationBatchQueueView: View {
    @ObservedObject var storage: StorageMigrationViewModel
    @ObservedObject private var progress: MigrationProgressModel
    var mode: MigrationProgressDisplayMode = .detailed
    init(storage: StorageMigrationViewModel, mode: MigrationProgressDisplayMode = .detailed) {
        self.storage = storage; self.progress = storage.progressState; self.mode = mode
    }
    var body: some View {
        DebugComponentBoundary("MigrationBatchQueueView") {
            MigrationBatchQueueContent(items: storage.batchQueue, phase: storage.batchPhase,
                current: progress.value?.overallFraction, paused: storage.isPaused, status: storage.batchStatus, waiting: progress.value?.waitingForResources == true, mode: mode)
        }
    }
}

/// A definite viewport prevents the queue from collapsing under a tall progress graph.
struct MigrationBatchQueueContent: View {
    let items: [MigrationBatchItem]
    let phase: MigrationBatchPhase
    let current: Double?
    let paused: Bool
    let status: String?
    var waiting = false
    var mode: MigrationProgressDisplayMode = .detailed
    private var progressStatus: TaskProgressStatus {
        if paused { return .paused }
        if items.contains(where: { [.checking, .running].contains($0.state) }) { return waiting ? .waiting : .active }
        if !items.isEmpty && (phase == .prepared || items.allSatisfy({ $0.state == .completed })) { return .completed }
        if items.contains(where: { [.failed, .attention, .cancelled, .interrupted].contains($0.state) }) { return .failed }
        return .idle
    }
    @State private var showingAll = false
    private var viewportHeight: CGFloat {
        min(mode == .detailed ? 220 : 140, max(95, 28 + CGFloat(items.count) * (mode == .detailed ? 56 : 28)))
    }
    var body: some View {
        DebugComponentBoundary("MigrationBatchQueueContent") {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L10n.format("已完成 %d/%d 个项目", items.filter { $0.state == .completed }.count, items.count))
                        if paused { Text(L10n.tr("已暂停")) }
                        Spacer()
                        Button(L10n.tr("查看全部任务")) { showingAll = true }
                            .popover(isPresented: $showingAll) {
                                VStack(alignment: .leading, spacing: 12) {
                                    HStack {
                                        Text(L10n.tr("批量任务队列")).font(.headline)
                                        Spacer()
                                        Button(L10n.tr("关闭")) { showingAll = false }
                                    }
                                    rows(detailed: true, fullPaths: true)
                                }.padding(16).frame(width: 600, height: 400)
                            }
                    }.font(.caption)
                    Text(L10n.format(items.allSatisfy { $0.logicalBytes != nil } ? "合计逻辑容量：%@" : "已知逻辑容量：%@（仍有项目待统计）",
                        ByteCountFormatter.string(fromByteCount: MigrationBatchSnapshot.knownBytes(items.map(\.logicalBytes)), countStyle: .file)))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    TaskProgressBar(title: L10n.tr([.checking, .prepared].contains(phase) ? "方案检查进度" : "批次进度"),
                        fraction: MigrationBatchSnapshot.fraction(items: items, phase: phase, current: current),
                        status: progressStatus, operationID: phase.rawValue)
                        .help(L10n.tr("批次百分比按项目数量和当前项目阶段估算。"))
                    rows(detailed: mode == .detailed)
                    if mode == .detailed, let status { Text(status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                }.padding(4)
            } label: { Text(L10n.tr("批量任务队列")) }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
    private func rows(detailed: Bool, fullPaths: Bool = false) -> some View {
        Table(items) {
            TableColumn("#") { item in
                Text(String((items.firstIndex(where: { $0.id == item.id }) ?? 0) + 1)).monospacedDigit().foregroundStyle(.secondary)
            }.width(28)
            TableColumn(L10n.tr("项目")) { item in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: item.state.symbol)
                        .foregroundStyle(item.state == .completed ? Color.green : [.failed, .attention, .interrupted].contains(item.state) ? .orange : .secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).fontWeight(.medium)
                        if detailed {
                            Text(item.source).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(item.source).textSelection(.enabled)
                            if let message = item.message { Text(message).foregroundStyle(.orange).lineLimit(fullPaths ? 3 : 1).help(message).textSelection(.enabled) }
                        }
                    }
                }.font(.caption)
            }.width(min: 180, ideal: 320)
            TableColumn(L10n.tr("逻辑容量")) { item in
                VStack(alignment: .trailing, spacing: 2) {
                    Text(item.logicalBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? L10n.tr("统计中")).monospacedDigit()
                    if item.capacityEstimated == true { Text(L10n.tr("上次统计")).foregroundStyle(.secondary) }
                }.font(.caption)
            }.width(105)
            TableColumn(L10n.tr("状态")) { Text($0.state.title).font(.caption).foregroundStyle(.secondary) }.width(90)
        }.frame(height: fullPaths ? 310 : viewportHeight)
    }
}
