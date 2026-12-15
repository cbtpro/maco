import Foundation
import Combine

struct MigrationExecutionResult {
    let needsAttention: Bool
    let awaitingApplicationValidation: Bool
    let canResumeCleanup: Bool
    var requiresRecheck: Bool { needsAttention && !awaitingApplicationValidation && !canResumeCleanup }
    let title: String
    let message: String?
    init(record: MigrationRecord?, error: String?) {
        let validationMessage = record.map { L10n.tr($0.request.profile.validationMessageKey) }
        awaitingApplicationValidation = record?.phase == .completed && record?.awaitingApplicationValidation == true &&
            record?.originalRemoved != true && record?.originalCleanupStarted != true &&
            (record?.message == nil || record?.message == validationMessage) && (error == nil || error == validationMessage)
        canResumeCleanup = record?.phase == .completed && record?.originalCleanupStarted == true && record?.originalRemoved != true
        let finished = record.map { [MigrationRecord.Phase.completed, .restored, .vendorBackupReady].contains($0.phase) } ?? false
        needsAttention = error != nil || !finished ||
            (record?.phase == .completed && record?.originalRemoved != true)
        title = awaitingApplicationValidation ? L10n.tr("文件迁移已验证，等待应用验证") :
            canResumeCleanup ? L10n.tr("内置原件清理未完成") : needsAttention ? L10n.tr("迁移操作未完成") : (record?.phase.title ?? L10n.tr("迁移操作未完成"))
        message = error ?? record?.message
    }
}

struct MigrationReviewItem: Identifiable, Equatable {
    var id: String { source }
    let application: String
    let title: String
    let source: String
    let target: String
    let bytes: Int64
    let allocatedBytes: Int64
    let requiredBytes: Int64
    let files: Int
    let ignoredMetadata: Int
    let method: MigrationTransferMethod
    let archiveVolume: MigrationArchiveVolume
    let vendorOnly: Bool
    let applicationValidation: Bool
    var performancePolicy: MigrationExecutionPolicy? = nil
    var capacityKnown = true
    var capacityEstimated = false
    var appleDevelopment = false

    var stages: [String] {
        let base = vendorOnly ? MigrationStages.docker(archive: method == .sevenZip) : MigrationStages.migrate(archive: method == .sevenZip)
        var stages = ["退出应用并检查占用"] + base
        if applicationValidation { stages.insert("验证应用并确认清理", at: stages.count - 1) }
        return stages
    }
    func strategy(for title: String) -> String {
        if title == "退出应用并检查占用" { return L10n.tr("请求相关应用正常退出，并检查后台任务和源目录占用；不会强制杀进程。") }
        if title == "创建 7z 分包" {
            return L10n.format("7-Zip 使用 %d 个线程，分包直接写到外置磁盘，内置磁盘不暂存压缩包。", performancePolicy?.limits.archiveThreads ?? 1)
        }
        if title.hasPrefix("解包") || title == "创建外置运行副本" && method == .sevenZip { return L10n.tr("从外置 7z 分包解包，并恢复 macOS 文件元数据；之后独立校验。") }
        if title.contains("复制") || title == "创建外置运行副本" {
            return L10n.format("最多 %d 个文件并发复制，共享总资源预算；完成后独立校验。", performancePolicy?.limits.copyWorkers ?? 1)
        }
        if title.contains("同步") { return L10n.tr("将副本文件与目录同步到磁盘，再进入下一步校验或切换。") }
        if title == "切换原路径链接" { return L10n.tr("同盘改名保留原件，再建立原路径符号链接；不在内置盘复制另一份原件。") }
        if title == "验证应用并确认清理" { return L10n.tr(appleDevelopment ? "保留内置原件，等待用户验证 Xcode 项目构建与模拟器后单独确认清理。" : "保留内置原件，等待用户验证 AI 工具能正常读取模型后单独确认清理。") }
        if title == "清理内置原件" { return L10n.tr("只有副本与原路径验证通过后才释放内置原件，外置数据和独立备份继续保留。") }
        if title == "准备 Docker 官方迁移路径" { return L10n.tr("只准备已验证的备份与目标路径；之后在 Docker 官方设置中手动变更磁盘位置。") }
        return L10n.tr("逐文件核对内容与元数据，复核来源或副本；出现不一致时停止并按事务状态恢复。")
    }
}

@MainActor
final class MigrationReviewModel: ObservableObject, Identifiable {
    enum Step: Int, CaseIterable, Identifiable {
        case items, strategy, stages, confirmation
        var id: Self { self }
        var title: String {
            switch self {
            case .items: return L10n.tr("检查方案")
            case .strategy: return L10n.tr("传输方案")
            case .stages: return L10n.tr("执行步骤")
            case .confirmation: return L10n.tr("最终确认")
            }
        }
    }
    let id = UUID()
    @Published private(set) var items: [MigrationReviewItem]
    @Published private(set) var revision: UUID
    @Published private(set) var step: Step = .items
    @Published private(set) var hasCommonCheck: Bool
    @Published var method: MigrationTransferMethod { didSet { acknowledged = false } }
    @Published var archiveVolume: MigrationArchiveVolume { didSet { acknowledged = false } }
    @Published var selectedIndex = 0
    @Published var acknowledged = false
    init(items: [MigrationReviewItem], revision: UUID, checked: Bool = true) {
        self.items = items; self.revision = revision
        hasCommonCheck = checked
        method = items.first?.method ?? .sevenZip
        archiveVolume = items.first?.archiveVolume ?? .mib512
    }
    var selected: MigrationReviewItem? { items.indices.contains(selectedIndex) ? items[selectedIndex] : items.first }
    var needsRecheck: Bool { !hasCommonCheck || items.isEmpty || items.contains { $0.method != method || $0.archiveVolume != archiveVolume } }
    var requiredBytes: Int64 { items.reduce(0) { current, item in let sum = current.addingReportingOverflow(item.requiredBytes); return sum.overflow ? Int64.max : sum.partialValue } }
    var startTitle: String {
        if !items.isEmpty && items.allSatisfy(\.vendorOnly) { return L10n.tr("开始备份 Docker") }
        return L10n.tr(items.count > 1 ? "开始批量迁移" : "开始迁移")
    }
    func isCurrent(_ value: UUID?) -> Bool { value == revision && !needsRecheck }
    func canAdvance(currentRevision: UUID?, checking: Bool) -> Bool {
        !checking && hasCommonCheck && !items.isEmpty && step != .confirmation && (step == .items || isCurrent(currentRevision))
    }
    func next(currentRevision: UUID?, checking: Bool) {
        guard canAdvance(currentRevision: currentRevision, checking: checking), let next = Step(rawValue: step.rawValue + 1) else { return }
        step = next
    }
    func back() { if let previous = Step(rawValue: step.rawValue - 1) { step = previous; acknowledged = false } }
    func canStart(currentRevision: UUID?, checking: Bool) -> Bool {
        step == .confirmation && acknowledged && !checking && !items.isEmpty && isCurrent(currentRevision)
    }
    func update(items: [MigrationReviewItem], revision: UUID) {
        let preserveDraft = !hasCommonCheck
        let newPerformancePolicy = self.items.first?.performancePolicy != items.first?.performancePolicy
        self.items = items; self.revision = revision
        hasCommonCheck = true
        if !preserveDraft {
            method = items.first?.method ?? method; archiveVolume = items.first?.archiveVolume ?? archiveVolume
        }
        if newPerformancePolicy { archiveVolume = items.first?.archiveVolume ?? archiveVolume }
        selectedIndex = min(selectedIndex, max(0, items.count - 1)); acknowledged = false
        if step.rawValue > Step.strategy.rawValue { step = .strategy }
    }
    func invalidateCommonCheck() { hasCommonCheck = false; acknowledged = false }
    func restartChecks() { step = .items; invalidateCommonCheck() }
}

// Adapter keeps the review state separate from the mutable execution ViewModel.
extension MigrationReviewItem {
    init(plan: MigrationPlan) {
        application = plan.request.application.name
        title = plan.request.profile == .generic ? plan.request.application.name : L10n.tr(plan.request.profile.titleKey)
        source = plan.request.source.path; target = plan.request.targetRoot.path
        bytes = plan.bytes; allocatedBytes = plan.allocatedBytes; requiredBytes = plan.requiredBytes
        files = plan.fileCount; ignoredMetadata = plan.ignoredMetadataCount
        method = plan.request.transferMethod; archiveVolume = plan.request.archiveVolume
        vendorOnly = plan.request.profile.usesVendorMigration
        applicationValidation = plan.request.profile.requiresApplicationValidation
        appleDevelopment = plan.request.profile.isAppleDevelopment
        performancePolicy = plan.request.performancePolicy
    }
}


struct MigrationRestorePlan {
    let bytes: Int64
    let files: Int
    let requiredBytes: Int64
    let availableBytes: Int64
}

@MainActor
final class MigrationRestoreReviewModel: ObservableObject {
    @Published private(set) var plan: MigrationRestorePlan?
    @Published private(set) var checking = false
    @Published private(set) var error: String?
    @Published var acknowledged = false
    @Published private(set) var started = false
    private var cancellation: MigrationCancellation?
    let progressState = MigrationProgressModel()
    let record: MigrationRecord
    init(record: MigrationRecord) { self.record = record }
    var canStart: Bool { plan != nil && acknowledged && !checking && !started && error == nil }
    func check(storage: StorageMigrationViewModel) async {
        guard !checking, !started, !storage.isBusy else { return }
        checking = true; plan = nil; acknowledged = false; error = nil
        let cancellation = MigrationCancellation(); self.cancellation = cancellation
        defer { checking = false; self.cancellation = nil }
        progressState.value = nil
        do {
            plan = try await storage.inspectRestore(record, cancellation: cancellation) { [weak self] record in
                Task { @MainActor in self?.progressState.value = record.workProgress }
            }
        }
        catch { self.error = error is CancellationError ? L10n.tr("恢复检查已取消。") : error.localizedDescription }
    }
    func stopADB(storage: StorageMigrationViewModel) async {
        guard !checking, !started, record.externalSDK != nil else { return }
        checking = true; acknowledged = false; plan = nil
        do { try await storage.stopExternalSDKADB(record); error = nil }
        catch { self.error = error.localizedDescription }
        checking = false
        if error == nil { await check(storage: storage) }
    }
    func cancelCheck() { cancellation?.cancel() }
    func start(storage: StorageMigrationViewModel) {
        guard canStart, !storage.isBusy else { return }
        started = true
        storage.restore(record)
    }
}
