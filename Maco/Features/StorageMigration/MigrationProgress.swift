import Foundation
import Combine

@MainActor
final class MigrationProgressModel: ObservableObject {
    @Published var value: MigrationWorkProgress?
}

/// Observed transfer detail, separate from tar-stream byte progress.
struct MigrationTransferActivity: Codable, Equatable {
    enum Operation: String, Codable { case creatingArchive, readingArchive, transferringFile }
    let operation: Operation
    var name: String?
    var partIndex: Int?
    var partCount: Int?
    var generatedParts: Int?
    var bytes: Int64?
    var totalBytes: Int64?
    var finished: Bool? = nil

    var summary: String {
        if finished == true {
            if let count = partCount { return L10n.format("已处理 %@ 个分包", String(count)) }
            if operation == .transferringFile { return L10n.format("已迁移：%@", name ?? "—") }
        }
        switch operation {
        case .creatingArchive: return L10n.format("正在创建：%@", name ?? L10n.tr("等待分包生成"))
        case .readingArchive: return name.map { L10n.format("正在读取：%@", $0) } ?? L10n.tr("正在读取分包，等待当前文件信息")
        case .transferringFile: return L10n.format("正在迁移：%@", name ?? "—")
        }
    }
    var detail: String {
        var values: [String] = []
        if let partIndex {
            values.append(partCount.map { L10n.format("第 %@ / %@ 包", String(partIndex), String($0)) }
                ?? L10n.format("第 %@ 包", String(partIndex)))
        }
        if let generatedParts { values.append(L10n.format("已生成 %@ 包", String(generatedParts))) }
        if let bytes {
            let current = ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
            let amount = totalBytes.map { current + " / " + ByteCountFormatter.string(fromByteCount: max(0, $0), countStyle: .file) } ?? current
            values.append(L10n.format(operation == .readingArchive ? "读取位置：%@" : "当前包大小：%@", amount))
        }
        return values.joined(separator: " · ")
    }
}

struct MigrationWorkProgress: Codable, Equatable {
    var stage: String
    var completedBytes: Int64 = 0
    var totalBytes: Int64?
    var completedFiles: Int = 0
    var totalFiles: Int?
    var overallFraction: Double?
    var waitingForResources = false
    var toolCommand: Bool?
    var stageIndex: Int?
    var stages: [String]?
    /// Optional dependency graph for executors that report branching work. Older checkpoints remain readable.
    var workflow: MigrationWorkflow?
    var stageActivities: [String: MigrationTransferActivity]?
    var resolvedWorkflow: MigrationWorkflow? {
        let graph: MigrationWorkflow
        if let workflow, (try? workflow.layers()) != nil { graph = workflow }
        else {
            guard let stages, !stages.isEmpty, let index = stageIndex, stages.indices.contains(index) else { return nil }
            graph = MigrationWorkflow.serial(stages, current: index, finished: overallFraction.map { $0 >= 1 } ?? false,
                fraction: stageFraction, waiting: waitingForResources)
        }
        return .init(nodes: graph.nodes.map { value in
            var node = value
            if node.status != .pending, let activity = stageActivities?[node.id] { node.activity = activity }
            return node
        })
    }
    var stageFraction: Double? {
        let values = [totalBytes.flatMap { $0 > 0 ? min(1, Double(completedBytes) / Double($0)) : nil },
                      totalFiles.flatMap { $0 > 0 ? min(1, Double(completedFiles) / Double($0)) : nil }].compactMap { $0 }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

}

/// Coalesces frequent chunk notifications before they reach SwiftUI (at most once per second).
final class MigrationProgressReporter {
    private let mutex = NSRecursiveLock()
    private var record: MigrationRecord
    private var snapshot: MigrationWorkProgress
    private var stageIndex = 0
    private var stageCount = 1
    private var lastEmission = -Double.infinity
    private let progress: (MigrationRecord) -> Void
    private let stages: [String]?
    private var activities: [String: MigrationTransferActivity] = [:]
    var checkpoint: ((MigrationRecord) -> Void)?
    init(record: MigrationRecord, stages: [String]? = nil, progress: @escaping (MigrationRecord) -> Void) {
        self.record = record; self.progress = progress; self.stages = stages
        activities = record.workProgress?.stages == stages ? (record.workProgress?.stageActivities ?? [:]) : [:]
        snapshot = .init(stage: "正在扫描数据")
    }
    func begin(_ record: MigrationRecord, _ stage: String, index: Int, count: Int, bytes: Int64?, files: Int?) {
        mutex.lock(); defer { mutex.unlock() }
        self.record = record; stageIndex = index; stageCount = count
        snapshot = .init(stage: stage, totalBytes: bytes, totalFiles: files, overallFraction: Double(index) / Double(max(1, count)))
        snapshot.stageIndex = index
        snapshot.stages = stages
        snapshot.stageActivities = activities.isEmpty ? nil : activities
        self.record.workProgress = snapshot
        checkpoint?(self.record)
        emit(force: true)
    }
    func activity(_ value: MigrationTransferActivity) {
        mutex.lock(); defer { mutex.unlock() }
        guard stages?.indices.contains(stageIndex) == true else { return }
        let key = "stage-" + String(stageIndex)
        let previous = activities[key]
        activities[key] = value
        snapshot.stageActivities = activities
        if previous?.name != value.name || previous?.partIndex != value.partIndex || previous?.finished != value.finished {
            MigrationLog.shared.write("transfer.activity", fields: ["id": record.id.uuidString, "stageIndex": stageIndex,
                "operation": value.operation.rawValue, "name": value.name ?? "", "part": value.partIndex ?? 0,
                "parts": value.partCount ?? 0, "generatedParts": value.generatedParts ?? 0, "finished": value.finished == true])
        }
        // The next ordinary progress tick coalesces counters and detail in one UI update.
    }
    func update(bytes: Int64, files: Int) {
        mutex.lock(); defer { mutex.unlock() }
        snapshot.completedBytes = bytes; snapshot.completedFiles = files
        let byteFraction = snapshot.totalBytes.flatMap { $0 > 0 ? min(1, Double(bytes) / Double($0)) : nil }
        let fileFraction = snapshot.totalFiles.flatMap { $0 > 0 ? min(1, Double(files) / Double($0)) : nil }
        let values = [byteFraction, fileFraction].compactMap { $0 }
        let fraction = values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
        snapshot.overallFraction = min(0.99, (Double(stageIndex) + fraction) / Double(max(1, stageCount)))
        emit()
    }
    func waiting(_ value: Bool) { mutex.lock(); defer { mutex.unlock() }; snapshot.waitingForResources = value; emit(force: true) }
    /// Rollback must carry the last real counters and details into its journal/result,
    /// rather than overwriting them with the engine's older local record.
    func stopped(_ record: MigrationRecord) -> MigrationRecord {
        mutex.lock(); defer { mutex.unlock() }
        var result = record
        snapshot.waitingForResources = false
        snapshot.workflow = snapshot.resolvedWorkflow?.stoppingActiveNodes()
        result.workProgress = snapshot
        return result
    }
    @discardableResult func finish(_ record: MigrationRecord) -> MigrationRecord {
        mutex.lock(); defer { mutex.unlock() }
        self.record = record
        let incomplete = record.phase == .completed && !record.originalRemoved
        snapshot.stage = incomplete ? "迁移已验证，内置清理未完成" : record.phase.title
        snapshot.overallFraction = incomplete ? 0.99 : 1
        snapshot.waitingForResources = false
        if incomplete, let stages, !stages.isEmpty {
            var nodes = MigrationWorkflow.serial(stages, current: stages.count - 1, finished: true, fraction: nil, waiting: false).nodes
            let last = nodes.count - 1
            if record.awaitingApplicationValidation == true {
                let gate = MigrationWorkflow.Node(id: "application-validation", title: "验证应用并确认清理", dependencies: nodes[last].dependencies, status: .confirmation)
                nodes[last].dependencies = [gate.id]; nodes[last].status = .pending
                nodes.insert(gate, at: last)
            } else { nodes[last].status = .failed }
            snapshot.workflow = .init(nodes: nodes)
        } else { snapshot.workflow = nil }
        emit(force: true)
        checkpoint?(self.record)
        return self.record
    }
    private func emit(force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastEmission >= 1 else { return }
        lastEmission = now
        record.workProgress = snapshot
        #if !MACO_MIGRATION_HELPER
        MigrationLog.shared.write("progress", fields: ["id": record.id.uuidString, "stage": snapshot.stage,
            "index": stageIndex, "count": stageCount, "bytes": snapshot.completedBytes,
            "files": snapshot.completedFiles, "waiting": snapshot.waitingForResources,
            "overall": snapshot.overallFraction ?? -1])
        #endif
        progress(record)
    }
}

/// Titles and indices are shared with the engine's verified sequence, not guessed from a byte count.
enum MigrationStages {
    static func migrate(archive: Bool) -> [String] {
        ["校验原始数据"] + (archive ? ["创建 7z 分包", "解包迁移前备份"] : ["复制迁移前备份"]) +
        ["校验备份", "同步备份到磁盘", "复核原始数据", "创建运行副本（优先 APFS 克隆）", "校验运行副本",
         "同步运行副本到磁盘", "切换前复核原始数据", "切换原路径链接", "校验保留原件",
         "通过原路径校验", "最终校验备份", "清理内置原件"]
    }
    static func docker(archive: Bool) -> [String] {
        ["校验 Docker 原始数据"] + (archive ? ["创建 7z 分包", "解包 Docker 备份"] : ["复制 Docker 备份"]) +
        ["校验备份", "同步备份到磁盘", "复核原始数据", "准备 Docker 官方迁移路径"]
    }
    static let restore = ["校验当前外置数据", "复制回内置磁盘", "校验恢复副本", "同步恢复副本到磁盘", "复核外置数据", "切换为内置目录"]
}


struct MigrationWorkflow: Codable, Equatable {
    enum Status: String, Codable {
        case pending, running, completed, paused, waiting, confirmation, failed, skipped
        var isFinished: Bool { self == .completed || self == .skipped }
        var title: String {
            switch self {
            case .pending: return L10n.tr("待执行")
            case .running: return L10n.tr("执行中")
            case .completed: return L10n.tr("已完成")
            case .paused: return L10n.tr("已暂停")
            case .waiting: return L10n.tr(MigrationSessionState.isLocked ? "等待解锁" : "等待资源")
            case .confirmation: return L10n.tr("等待确认")
            case .failed: return L10n.tr("失败")
            case .skipped: return L10n.tr("已跳过")
            }
        }
    }
    struct Node: Codable, Equatable, Identifiable {
        let id: String
        let title: String
        var dependencies: [String] = []
        var status: Status = .pending
        var fraction: Double?
        var activity: MigrationTransferActivity? = nil
    }
    let nodes: [Node]
    var remainingCount: Int { nodes.filter { !$0.status.isFinished }.count }
    var focusID: String? {
        nodes.first { [.running, .paused, .waiting, .confirmation, .failed].contains($0.status) }?.id
            ?? nodes.first { !$0.status.isFinished }?.id ?? nodes.last?.id
    }
    func layers() throws -> [[Node]] {
        guard nodes.count <= 128, Set(nodes.map(\.id)).count == nodes.count,
              nodes.allSatisfy({ !$0.id.isEmpty }) else { throw CocoaError(.fileReadCorruptFile) }
        let ids = Set(nodes.map(\.id))
        guard nodes.allSatisfy({ node in Set(node.dependencies).count == node.dependencies.count && node.dependencies.allSatisfy { $0 != node.id && ids.contains($0) } }) else { throw CocoaError(.fileReadCorruptFile) }
        var result: [[Node]] = [], placed = Set<String>()
        while placed.count < nodes.count {
            let ready = nodes.filter { !placed.contains($0.id) && $0.dependencies.allSatisfy { placed.contains($0) } }
            guard !ready.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            result.append(ready); placed.formUnion(ready.map(\.id))
        }
        return result
    }
    /// Result pages must not keep animating the last recorded active stage after an error.
    func stoppingActiveNodes() -> MigrationWorkflow {
        .init(nodes: nodes.map { value in
            var node = value
            if [.running, .waiting, .paused].contains(node.status) { node.status = .failed }
            return node
        })
    }
    func displaying(showCompleted: Bool, paused: Bool) -> MigrationWorkflow {
        let values = nodes.filter { showCompleted || !$0.status.isFinished }
        let ids = Set(values.map(\.id))
        return .init(nodes: values.map { value in
            var node = value
            node.dependencies = node.dependencies.filter { ids.contains($0) }
            if paused && [.running, .waiting].contains(node.status) { node.status = .paused }
            return node
        })
    }
    static func serial(_ titles: [String], current: Int, finished: Bool, fraction: Double?, waiting: Bool) -> MigrationWorkflow {
        .init(nodes: titles.enumerated().map { index, title in
            .init(id: "stage-" + String(index), title: title,
                  dependencies: index == 0 ? [] : ["stage-" + String(index - 1)],
                  status: finished || index < current ? .completed : (index == current ? (waiting ? .waiting : .running) : .pending),
                  fraction: index == current ? fraction : nil)
        })
    }
}
