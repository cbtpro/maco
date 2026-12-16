import SwiftUI

struct MigrationReviewWizardView: View {
    @ObservedObject var review: MigrationReviewModel
    let checkingPlan: Bool
    let currentRevision: UUID?
    @ObservedObject var processInspection: MigrationProcessInspectionModel
    private var checking: Bool { checkingPlan || processInspection.checking }
    @ObservedObject var progress: MigrationProgressModel
    let checkCommon: () -> Void
    let checkTransfer: () -> Void
    let cancelCheck: () -> Void
    let close: () -> Void
    let start: () -> Void
    var performanceReport: SystemPerformanceReport? = nil
    var performanceNotice: String? = nil
    var testPerformance: () -> Void = {}
    @State private var projectSort: [KeyPathComparator<MigrationReviewItem>] = []

    var body: some View {
        DebugComponentBoundary("MigrationReviewWizardView") {
            VStack(alignment: .leading, spacing: 14) {
                MacoPageHeader("检视迁移方案")
                HStack(spacing: 10) {
                    ForEach(MigrationReviewModel.Step.allCases) { step in
                        HStack(spacing: 5) {
                            Image(systemName: step.rawValue < review.step.rawValue ? "checkmark.circle.fill" : "\(step.rawValue + 1).circle.fill")
                            Text(step.title)
                        }.font(.callout).foregroundStyle(step == review.step ? Color.accentColor : Color.secondary)
                        if step != .confirmation { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                    }
                }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch review.step {
                        case .items: itemsPage
                        case .strategy: strategyPage
                        case .stages: stagesPage
                        case .confirmation: confirmationPage
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                }
                Divider()
                if review.step == .confirmation {
                    Toggle(L10n.tr("我已保存工作、停止相关任务，并确认以上来源、目标及原件释放规则。"), isOn: $review.acknowledged)
                        .toggleStyle(.checkbox)
                        .fixedSize(horizontal: false, vertical: true)
                        .disabled(checking)
                }
                HStack {
                    Button(L10n.tr("关闭窗口"), action: close).disabled(checking)
                    if checkingPlan { Button(L10n.tr("取消检查"), action: cancelCheck) }
                    Spacer()
                    if review.step != .items { Button(L10n.tr("上一步")) { review.back() }.disabled(checking) }
                    if review.step == .confirmation {
                        Button(review.startTitle) {
                            if review.canStart(currentRevision: currentRevision, checking: checking) { start() }
                        }.buttonStyle(MacoButtonStyle(prominent: true))
                            .disabled(!review.canStart(currentRevision: currentRevision, checking: checking))
                    } else {
                        Button(L10n.tr("下一步")) { review.next(currentRevision: currentRevision, checking: checking) }
                            .buttonStyle(MacoButtonStyle(prominent: true))
                            .disabled(!review.canAdvance(currentRevision: currentRevision, checking: checking))
                    }
                }
            }
            .padding(24).background(MacoPalette.canvas).frame(minWidth: 680, idealWidth: 760, minHeight: 500, idealHeight: 590)
            .interactiveDismissDisabled(checking)
            .onChange(of: review.method) { _ in updateTransferIfNeeded() }
            .onChange(of: review.archiveVolume) { _ in updateTransferIfNeeded() }
            .onChange(of: review.step) { step in if step == .strategy { updateTransferIfNeeded() } }
        }
    }
    private func updateTransferIfNeeded() {
        if review.hasCommonCheck && !checking && !review.isCurrent(currentRevision) { checkTransfer() }
    }
    private var itemsPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("在此检查来源、目标和完整容量。之后切换传输方式会复用结果，只检查传输差异。"))
            projectTable
            capacitySummary
            Button(L10n.tr(review.hasCommonCheck ? "重新检查基础方案" : "检查方案"), action: checkCommon).disabled(checking)
            if review.hasCommonCheck {
                Label(L10n.tr("基础方案已检查，可继续选择传输方式。"), systemImage: "checkmark.circle").foregroundStyle(.secondary)
                Text(L10n.tr("目标磁盘已通过方案预检；执行前仍会复核磁盘身份、格式和剩余空间。"))
                    .font(.caption).foregroundStyle(.secondary)
            } else if !checking {
                Text(L10n.tr("请先完成本步检查，再继续。")) .font(.caption).foregroundStyle(.secondary)
            }
            if checkingPlan { MigrationProgressTile(state: progress, fallback: nil, showCancel: false, canCancel: false) {} }
            Label(L10n.tr(DistributionCapabilities.controlsOtherApplications ? "开始迁移时，Maco 会先尝试正常结束占用应用和相关开发任务，再重新检查。无法安全结束的进程会显示名称、PID 和原因，不会强制杀死系统服务。" : DistributionCapabilities.manualProcessPreparation), systemImage: "info.circle")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

        }
    }
    private var projectTable: some View {
        Table(review.items.sorted(using: projectSort), sortOrder: $projectSort) {
            TableColumn(L10n.tr("顺序")) { item in Text(String((review.items.firstIndex(where: { $0.id == item.id }) ?? 0) + 1)).monospacedDigit() }.width(40)
            TableColumn(L10n.tr("项目"), value: \.title) { Text($0.title).help($0.title) }.width(min: 110, ideal: 150)
            TableColumn(L10n.tr("程序"), value: \.application) { Text($0.application).help($0.application) }.width(min: 80, ideal: 120)
            TableColumn(L10n.tr("逻辑容量"), value: \.bytes) { item in
                Text(item.capacityKnown ? bytes(item.bytes) : L10n.tr("统计中")).monospacedDigit()
            }.width(min: 80, ideal: 100)
            TableColumn(L10n.tr("当前占盘"), value: \.allocatedBytes) { item in
                Text(review.hasCommonCheck ? bytes(item.allocatedBytes) : "—").monospacedDigit()
            }.width(min: 80, ideal: 100)
            TableColumn(L10n.tr("文件与链接"), value: \.files) { Text(review.hasCommonCheck ? String($0.files) : "—").monospacedDigit() }.width(min: 70, ideal: 90)
            TableColumn(L10n.tr("容量状态")) { item in
                Text(L10n.tr(item.capacityEstimated ? "上次统计" : (item.capacityKnown ? "完整统计" : "容量待统计")))
            }.width(min: 75, ideal: 85)
            TableColumn(L10n.tr("来源目录"), value: \.source) { item in
                Text(item.source).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(item.source)
                    .contextMenu { Button(L10n.tr("复制路径")) { copy(item.source) } }
            }.width(min: 200, ideal: 300)
        }.macoTable().frame(height: tableHeight(review.items.count))
    }
    private var capacitySummary: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.format(review.items.allSatisfy(\.capacityKnown) ? "合计逻辑容量：%@" : "已知逻辑容量：%@（仍有项目待统计）",
                bytes(MigrationBatchSnapshot.knownBytes(review.items.map { $0.capacityKnown ? $0.bytes : nil }))))
                .font(.callout.weight(.medium)).monospacedDigit()
            ForEach(Array(Set(review.items.map(\.target))).sorted(), id: \.self) { target in
                Text(L10n.format("目标磁盘：%@", target)).font(.caption).textSelection(.enabled)
                    .contextMenu { Button(L10n.tr("复制路径")) { copy(target) } }
            }
        }
    }
    private func tableHeight(_ count: Int) -> CGFloat { min(300, max(95, 30 + CGFloat(count) * 30)) }
    private func copy(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }

    private var strategyPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("切换方式自动更新所需空间；选择 7z 时检查压缩组件，调整分包大小不重复扫描目录或检查组件。"))
            performanceSection
            Picker(L10n.tr("传输方式"), selection: $review.method) {
                ForEach(MigrationTransferMethod.allCases) { Text(L10n.tr($0.titleKey) + ($0 == (review.items.contains(where: \.appleDevelopment) ? .direct : .sevenZip) ? L10n.tr("（推荐）") : "")).tag($0) }
            }.pickerStyle(.radioGroup).disabled(checking)
            if review.method == .sevenZip {
                HStack {
                    Text(L10n.tr("分包大小"))
                    Picker(L10n.tr("分包大小"), selection: $review.archiveVolume) {
                        ForEach(MigrationArchiveVolume.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden().frame(width: 120).disabled(checking)
                }
                Text(L10n.tr("按已检视的线程策略分包压缩到外置盘，再解包校验；适合海量小文件。"))
                Text(L10n.tr("压缩分包保留，只解包一次；运行副本优先使用 APFS 写时复制，不支持时自动普通复制。空间检查按普通复制预留。"))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(L10n.tr("受限逐文件复制；无需压缩解包，适合大文件或不可压缩数据。"))
            }
            if !review.isCurrent(currentRevision) {
                if !checking {
                    Label(L10n.tr("传输差异检查未完成，请重试；需要重新扫描时返回第一步。"), systemImage: "exclamationmark.circle")
                    Button(L10n.tr("重试传输检查"), action: checkTransfer)
                }
            } else {
                Label(L10n.tr("当前方案已检查，可继续检视执行步骤。"), systemImage: "checkmark.circle").foregroundStyle(.secondary)
                Text(L10n.format("外置磁盘至少需要 %@，用于数据、独立备份及预留空间。", bytes(review.requiredBytes)))
            }
            if checking { MigrationProgressTile(state: progress, fallback: nil, showCancel: false, canCancel: false) {} }
        }
    }
    private var performanceSection: some View {
        GroupBox(L10n.tr("性能自适应策略")) {
            VStack(alignment: .leading, spacing: 8) {
                Text(review.items.first?.performancePolicy?.summary ?? L10n.tr("尚无可用测试结果，使用默认安全策略。"))
                    .font(.callout.weight(.medium))
                if let report = performanceReport {
                    Text(L10n.format("来源读取 %@/s · 目标写入 %@/s · 目标读取 %@/s",
                        bytes(Int64(report.source.readBytesPerSecond)), bytes(Int64(report.target.writeBytesPerSecond)), bytes(Int64(report.target.readBytesPerSecond))))
                    Text(L10n.format("CPU 单线程 %@/s · 并行 %@/s · 内存复制 %@/s",
                        bytes(Int64(report.singleCoreHashBytesPerSecond)), bytes(Int64(report.parallelHashBytesPerSecond)), bytes(Int64(report.memoryCopyBytesPerSecond))))
                    Text(L10n.format("测试时间：%@（结果缓存 30 分钟）", report.measuredAt.formatted(date: .abbreviated, time: .shortened)))
                        .foregroundStyle(.secondary)
                }
                if let performanceNotice { Text(performanceNotice).foregroundStyle(.secondary) }
                Text(L10n.tr("短时测试在已授权的来源父目录和目标目录各写入最多 64 MiB 临时文件，结束或取消时清理；不读取应用文件。结果为估计，运行中仍检查内存和温度压力。"))
                    .foregroundStyle(.secondary)
                Button(L10n.tr("重新测试性能"), action: testPerformance).disabled(checking || !review.hasCommonCheck)
            }.font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }

    private var stagesPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            if review.items.count > 1 {
                Text(L10n.tr("批量项目按顺序执行，失败或取消时停止后续项目；已完成项目保留结果。"))
                Text(L10n.tr("点击项目行查看该项目的执行步骤。")) .font(.caption).foregroundStyle(.secondary)
                Table(review.items, selection: Binding<String?>(get: { review.selected?.id }, set: { id in
                    if let index = review.items.firstIndex(where: { $0.id == id }) { review.selectedIndex = index }
                })) {
                    TableColumn(L10n.tr("项目"), value: \.title)
                    TableColumn(L10n.tr("逻辑容量")) { Text(bytes($0.bytes)).monospacedDigit() }.width(100)
                    TableColumn(L10n.tr("来源目录")) { Text($0.source).truncationMode(.middle).help($0.source).textSelection(.enabled) }
                }.macoTable().frame(height: tableHeight(review.items.count))

            }
            if let item = review.selected {
                MigrationWorkflowView(workflow: .init(nodes: item.stages.enumerated().map { index, title in
                    .init(id: "review-\(index)", title: title, dependencies: index == 0 ? [] : ["review-\(index - 1)"])
                }))
                Table(item.stages.enumerated().map { MigrationReviewStageRow(id: $0.offset + 1, title: L10n.tr($0.element), strategy: item.strategy(for: $0.element)) }) {
                    TableColumn(L10n.tr("步骤")) { Text(String($0.id)).monospacedDigit() }.width(45)
                    TableColumn(L10n.tr("阶段"), value: \.title).width(min: 140, ideal: 180)
                    TableColumn(L10n.tr("执行方案")) { row in
                        Text(row.strategy).font(.caption).lineLimit(3).fixedSize(horizontal: false, vertical: true).help(row.strategy).textSelection(.enabled)
                    }.width(min: 300, ideal: 500)
                }.frame(height: 340)
                Divider()
                Text(L10n.format("预检忽略 %@ 个 Finder .DS_Store 文件；资源叉、._ 文件和应用索引会保留并校验。", String(item.ignoredMetadata)))
                    .font(.caption).foregroundStyle(.secondary)
                Text(L10n.tr("只跨盘传输或解包一次，再用 APFS 写时复制创建运行副本；备份和运行数据各自修改互不影响，仍执行校验和失败恢复。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var confirmationPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("开始后将按以下已检查方案执行，请确认来源、目标和原件释放规则。"))
            projectTable
            capacitySummary
            if review.items.contains(where: \.vendorOnly) { Text(L10n.tr("Docker 仅自动备份；实际磁盘位置需在 Docker 官方设置中变更。")) }
            if review.items.contains(where: \.appleDevelopment) {
                Text(L10n.tr("先正常退出 Xcode、Simulator 并停止相关开发任务。推荐 APFS 外置 SSD，使用原路径软链接；请先验证项目构建和模拟器，再确认清理内置原件。"))
                Text(L10n.tr("使用 Xcode 前请连接外置磁盘。若原路径被其他数据占用，Maco 会停止操作，不会自动删除或覆盖该目录。"))
            }
            if review.items.contains(where: { $0.applicationValidation && !$0.appleDevelopment }) { Text(L10n.tr("AI 工具验证通过后，才单独确认清理内置原件。")) }
            Text(L10n.tr(review.method.titleKey)).font(.headline)
            if review.method == .sevenZip { Text(L10n.format("分包大小：%@", review.archiveVolume.title)) }
            Text(L10n.format("外置磁盘至少需要 %@，用于数据、独立备份及预留空间。", bytes(review.requiredBytes)))
            Text(L10n.tr("验证与恢复规则")) .font(.headline)
            if review.items.allSatisfy(\.vendorOnly) {
                Text(L10n.tr("本向导只创建并验证 Docker 备份，保留原始数据与设置；实际迁移和原件处理在 Docker 官方流程中完成。"))
            } else {
                Text(L10n.tr("保留外置独立备份，逐文件校验并通过原路径验证。切换前失败保留源目录；切换后按事务状态恢复。验证后才释放内置原件。"))
                Text(L10n.tr("原目录会保留符号链接，现有环境变量和项目路径无需修改；验证会通过原路径读取迁移后的文件。"))
            }
            Text(L10n.tr("恢复时需要内置空间，外置数据及备份会保留。请保持外置磁盘连接，迁移期间不要重新启动相关应用或下载任务。"))
            Text(review.items.first?.performancePolicy?.summary ?? L10n.tr("常规模式：单任务 · CPU 目标约 100%（单核）· 内存预算 2 GiB · 读写目标 256 MiB/s；普通节流等待不会终止迁移。"))
                .font(.caption).foregroundStyle(.secondary)
            if !review.isCurrent(currentRevision) { Label(L10n.tr("当前检查已失效，请返回传输方案重新检查。"), systemImage: "exclamationmark.circle") }
        }
    }
    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
}

private struct MigrationReviewStageRow: Identifiable { let id: Int; let title: String; let strategy: String }
