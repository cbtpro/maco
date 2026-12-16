import SwiftUI

struct StorageMigrationView: View {
    @StateObject private var model: StorageMigrationViewModel
    @StateObject private var taskWindow: MigrationTaskWindowController
    @StateObject private var volumeOverview = OverviewViewModel()
    @ObservedObject private var webOperations = WebFileOperations.shared

    private let onOpenLogs: () -> Void
    private let onOpenSpacePlans: () -> Void

    init(model: StorageMigrationViewModel? = nil, onOpenLogs: @escaping () -> Void = {}, onOpenSpacePlans: @escaping () -> Void = {}) {
        self.onOpenLogs = onOpenLogs
        self.onOpenSpacePlans = onOpenSpacePlans
        let value = model ?? StorageMigrationViewModel.shared
        _model = StateObject(wrappedValue: value)
        _taskWindow = StateObject(wrappedValue: model == nil ? .shared : MigrationTaskWindowController(storage: value))
    }
    @State private var showingXcodeGuide = false
    @State private var showingSafety = false
    @State private var showingDiskAccess = false
    @State private var showingFailedCleanup = false
    @SceneStorage("storageMigration.showingHistory") private var showingHistory = false
    @State private var expandedRecords: [UUID: Bool] = [:]

    var body: some View {
        DebugComponentBoundary("StorageMigrationView") {
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        pageHeader
                        #if MACO_APP_STORE
                        Text(L10n.tr("首次扫描请先通过“磁盘授权…”授权内置磁盘；迁移到外置盘前也需授权目标磁盘。授权后点击刷新识别项目，不会自动移动或删除数据。"))
                            .font(.caption).foregroundStyle(.secondary)
                        #endif
                        volumeSummary
                        MacoFlowLayout(spacing: 12) {
                            Picker(L10n.tr("磁盘管理功能"), selection: $showingHistory) {
                                Text(L10n.tr("数据迁移")).tag(false)
                                Text(L10n.tr("记录与恢复")).tag(true)
                            }.labelsHidden().pickerStyle(.segmented).frame(width: 260).disabled(model.isBusy)
                            if model.batchQueue.count > 1 && !model.isBusy {
                                Button(L10n.tr("查看批量迁移结果")) { taskWindow.showOperation() }
                            }
                            Menu(L10n.tr("更多操作")) {
                                Button(L10n.tr("Xcode 官方路径设置指南")) { showingXcodeGuide = true }
                                Button(L10n.tr("清理失败任务残留")) { model.refreshHistory(); showingFailedCleanup = true }
                                    .disabled(!model.canChangeCandidateSelection)
                            }.fixedSize()
                        }
                        if model.isCleaningArchives { ProgressView().controlSize(.small) }
                        if let status = model.archiveCleanupStatus { Text(status).font(.caption).foregroundStyle(.secondary) }
                        if showingHistory {
                            migrationHistory
                        } else {
                            MigrationCandidatesTableView(model: model, maximumHeight: max(180, min(460, geometry.size.height - 390)))


                        }
                    }.padding(24)
                }
                .sheet(isPresented: $showingFailedCleanup) { failedCleanupReview }
                .sheet(isPresented: $showingXcodeGuide) { XcodeStorageGuideView() }
                .disabled(taskWindow.diskManagementLocked || webOperations.hasActiveJob)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if taskWindow.diskManagementLocked {
                        HStack(spacing: 12) {
                            Label(L10n.tr("磁盘管理已锁定，其他功能仍可使用。"), systemImage: "lock.fill")
                            Spacer()
                            if taskWindow.hasSession { Button(L10n.tr("显示任务窗口")) { taskWindow.showCurrent() } }
                        }.font(.callout).padding(12).background(.bar)
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !showingHistory { migrationEntry.padding(12).background(.bar).disabled(taskWindow.diskManagementLocked) }
                }
                .navigationTitle(L10n.tr("磁盘管理"))
                .onAppear {
                    model.refreshHistory()
                    model.setCapacityVisible(!showingHistory)
                    if !showingHistory { model.scanIfNeeded() }
                }
                .onDisappear { model.setCapacityVisible(false) }
                .onChange(of: showingHistory) { history in
                    model.setCapacityVisible(!history)
                    if !history { model.scanIfNeeded() }
                }
                .alert(L10n.tr("迁移操作未完成"), isPresented: Binding(get: { model.shouldPresentErrorAlert && !model.isBusy && !taskWindow.hasSession }, set: { if !$0 && !taskWindow.hasSession { model.errorMessage = nil } })) {
                    Button(L10n.tr("好")) { model.errorMessage = nil }
                } message: { Text(model.errorMessage ?? "") }
            }
        }
    }

    private var failedCleanupReview: some View {
        VStack(alignment: .leading, spacing: 18) {
            MacoSheetHeader(title: "失败残留检视", subtitle: "仅处理已回滚任务；无法确认安全的目录会跳过。", symbol: "archivebox")
            Table(model.records.filter { $0.phase == .rolledBack }) {
                TableColumn(L10n.tr("项目")) { record in
                    Text(record.request.profile == .generic ? record.request.application.name : L10n.tr(record.request.profile.titleKey))
                }.width(min: 140, ideal: 180)
                TableColumn(L10n.tr("来源目录")) { Text($0.source.path).lineLimit(1).truncationMode(.middle).help($0.source.path) }
                TableColumn(L10n.tr("目标目录")) { Text($0.destination.path).lineLimit(1).truncationMode(.middle).help($0.destination.path) }
            }.macoTable()
            MacoNotice(text: "来源仍为链接、保留内置原件或无法确认的任务不会清理。执行时会重新检查，不处理已成功迁移的数据。", color: MacoPalette.warning)
            HStack {
                Button(L10n.tr("取消")) { showingFailedCleanup = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.tr("清理失败任务残留"), role: .destructive) { showingFailedCleanup = false; model.cleanFailedArchives() }
                    .disabled(model.records.allSatisfy { $0.phase != .rolledBack } || !model.canChangeCandidateSelection)
            }.macoInspectorFooter()
        }.macoSheet().frame(width: 780, height: 460)
    }

    private var externalSDKSelection: MigrationCandidate? {
        let ids = model.candidateTableSelectionIDs
        guard ids.count == 1 else { return nil }
        return model.candidates.first { ids.contains($0.id) && $0.profile == .androidSDK && $0.state == .external }
    }

    private var migrationEntry: some View {
        MacoAdaptiveToolbar {
            selectionSummary
        } trailing: {
            MacoFlowLayout(spacing: 8) {
            Button(L10n.tr("高级自定义迁移（未适配应用）")) { beginMigration(advanced: true) }
            if let sdk = externalSDKSelection {
                Button(L10n.tr("迁回内置磁盘…")) { model.prepareExternalSDKRestore(sdk) }
                    .buttonStyle(MacoButtonStyle(prominent: true)).disabled(model.preparingExternalSDK)
            } else {
                Button(model.selectedCandidates.count > 1 ? L10n.format("批量迁移 %d 项…", model.selectedCandidates.count) : L10n.tr("迁移…")) { beginMigration(advanced: false) }
                    .buttonStyle(MacoButtonStyle(prominent: true)).disabled(model.selectedCandidates.isEmpty)
            }
            }
        }.disabled(model.isBusy)
    }

    private func beginMigration(advanced: Bool) { taskWindow.showSetup(advanced: advanced) }

    private var migrationHistory: some View {
        VStack(alignment: .leading, spacing: 12) {
                GroupBox(L10n.tr("迁移记录与恢复")) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Spacer()
                            Button(L10n.tr("更新目录映射")) { model.updateDirectoryMaps() }.disabled(model.isBusy || model.records.isEmpty)
                            Button(L10n.tr("刷新记录")) { model.refreshHistory() }.disabled(model.isBusy)
                        }
                        if let status = model.directoryMapStatus { Text(status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                        if model.records.isEmpty { Text(L10n.tr("暂无迁移记录")).foregroundStyle(.secondary) }
                        ForEach(model.records) { record in
                            DisclosureGroup(isExpanded: recordExpansion(record)) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(record.source.path).font(.caption).textSelection(.enabled)
                                Text(record.destination.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                DisclosureGroup(L10n.tr("查看备份与恢复路径")) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        if record.externalSDK == nil { Text(L10n.format("迁移前备份：%@", record.backup.path)) }
                                        else { Text(L10n.format("配置备份位置：%@", record.transaction.appendingPathComponent("configuration-backup").path)) }
                                        if record.request.transferMethod == .sevenZip {
                                            Text(L10n.format("7z 分包：%@.001（恢复时需要整组分包）", record.archiveBase.path))
                                        }
                                        if !record.request.profile.usesVendorMigration && record.externalSDK == nil {
                                            Text(L10n.format(record.originalRemoved ? "内置原件已清理（历史路径）：%@" : "原目录改名保留（不新增一份数据）：%@", record.original.path))
                                            Text(L10n.format("仅执行恢复时才创建的内置路径：%@", record.restoreStaging.path))
                                            Text(L10n.tr("迁移时只在同一内置卷改名，便于原子切换与回滚；恢复时需在内置盘写入一份当前外置数据，校验后改名为原路径，不会再复制第二份。"))
                                        }
                                    }.font(.caption).textSelection(.enabled)
                                }
                                if let message = record.message { Text(message).font(.caption).foregroundStyle(.secondary) }
                                if record.phase == .externalRestoreReady {
                                    Button(L10n.tr("迁回内置磁盘…")) { taskWindow.showRestore(record) }.disabled(model.isBusy)
                                } else if record.phase == .vendorBackupReady {
                                    Text(L10n.tr("下一步：在 Docker 的 Settings → Resources → Advanced → Disk image location 中选择下方目标路径并应用。"))
                                        .font(.callout)
                                    HStack {
                                        Button(L10n.tr("打开 Docker")) { model.openDocker(record) }
                                        Button(L10n.tr("复制目标路径")) { model.copyDockerDestination(record) }
                                        Link(L10n.tr("官方迁移与恢复说明"), destination: URL(string: "https://docs.docker.com/desktop/troubleshoot-and-support/faqs/macfaqs/")!)
                                    }
                                    Text(L10n.tr("此记录仅表示备份已验证；Docker 的迁移结果请在 Docker 中确认，恢复时按官方备份流程使用保留的备份。"))
                                        .font(.caption).foregroundStyle(.secondary)
                                } else if record.phase == .completed {
                                    Button(L10n.tr("查看迁移结果")) { taskWindow.showOperation(); model.showResult(record) }.disabled(model.isBusy)
                                    if record.originalCleanupStarted == true && !record.originalRemoved {
                                        Button(L10n.tr("继续清理内置原件")) { taskWindow.showOperation(); model.resume(record) }.disabled(model.isBusy)
                                    } else if record.awaitingApplicationValidation == true {
                                        Text(L10n.tr(record.request.profile.validationMessageKey))
                                        Button(L10n.tr(record.request.profile.validationActionKey)) { taskWindow.showOperation(); model.confirmApplicationValidation(record) }.disabled(model.isBusy)
                                    }
                                    Text(L10n.tr("链接对新的路径访问立即生效；旧进程仍可能持有文件、当前目录或缓存。请重新打开相关应用，或关闭旧终端会话后新开会话；环境变量无需修改。"))
                                        .font(.caption).foregroundStyle(.secondary)
                                    HStack {
                                        if !record.request.application.path.isEmpty {
                                            Button(L10n.tr("重新打开应用")) { model.reopenApplication(record) }.disabled(model.isBusy)
                                        }
                                        Button(L10n.tr("打开新终端会话")) { model.openFreshTerminal(record) }.disabled(model.isBusy)
                                        Button(L10n.tr("恢复到原磁盘…")) { taskWindow.showRestore(record) }.disabled(model.isBusy)
                                    }
                                } else if !record.phase.isFinished {
                                    if record.canResume {
                                        Button(L10n.tr("从检查点继续…")) { taskWindow.showOperation(); model.resume(record) }.disabled(model.isBusy)
                                        Text(L10n.tr("继续前会重新验证已有数据。直接复制接着已验证的文件位置写入；7z 会重做未完成的当前压缩或解包阶段，并保留中断副本。"))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Button(L10n.tr("恢复中断的迁移")) { taskWindow.showOperation(); model.recover(record) }.disabled(model.isBusy)
                                }
                            }.padding(.top, 6)
                            } label: {
                                HStack {
                                    Text(record.request.profile == .generic ? record.request.application.name + " · " + record.request.directoryName : L10n.tr(record.request.profile.titleKey)).font(.callout.weight(.medium))
                                    Spacer()
                                    Text(record.isPaused == true ? L10n.tr("已暂停，可继续") : record.phase.title).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Divider()
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                Text(L10n.tr("外置磁盘需要保持连接。通用验证检查文件内容、权限及扩展属性，不代表已验证应用业务功能；迁移后请自行打开应用检查。恢复操作保留外置副本，并使用迁移后的最新数据。"))
                    .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var pageHeader: some View {
        MacoPageHeader(title: showingHistory ? "迁移记录与恢复" : "磁盘管理",
                       subtitle: showingHistory ? "查看任务状态、继续中断的迁移或恢复数据。" : "选择项目后点击“迁移…”，在独立窗口中设置并检视方案。") {
            MacoFlowLayout(spacing: 8) {
            Button(L10n.tr("磁盘授权…")) { showingDiskAccess.toggle() }.disabled(model.isBusy)
                .sheet(isPresented: $showingDiskAccess) {
                    VStack(alignment: .leading, spacing: 12) {
                        MacoSheetHeader(title: "磁盘与目录访问", subtitle: "按磁盘复用子目录权限，减少重复授权。", symbol: "externaldrive.badge.checkmark")
                        Text(L10n.tr("一次授权磁盘根目录，迁移、恢复及扫描复用子目录权限。不会移动或删除数据；系统隐私限制仍然生效。"))
                            .font(.callout)
                        Button(L10n.tr("授权内置磁盘根目录（/）")) { showingDiskAccess = false; model.authorizeDisk(URL(fileURLWithPath: "/", isDirectory: true)) }
                        ForEach(model.disks) { disk in
                            Button(L10n.format("授权外置磁盘：%@", disk.name)) { showingDiskAccess = false; model.authorizeDisk(URL(fileURLWithPath: disk.path, isDirectory: true)) }
                        }
                        HStack { Spacer(); Button(L10n.tr("完成")) { showingDiskAccess = false }.keyboardShortcut(.cancelAction) }.macoInspectorFooter()
                    }.macoSheet().frame(width: 580)
                }
            Button(action: onOpenSpacePlans) { Label(L10n.tr("空间方案"), systemImage: "list.bullet.rectangle.portrait") }.disabled(model.isBusy)
            Button(action: onOpenLogs) { Label(L10n.tr("操作日志"), systemImage: "list.bullet.rectangle") }
            Button { showingSafety.toggle() } label: {
                Label(L10n.tr("安全说明"), systemImage: "info.circle")
            }
            .popover(isPresented: $showingSafety, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.tr("迁移与清理说明")).font(.headline)
                    Text(L10n.tr("默认策略为单任务、单线程、2 GiB 内存和 256 MiB/s I/O；性能测试后在向导确认自适应线程、分包及总资源上限。"))
                    Text(L10n.tr("内存警告时降低 CPU 和读写速率，保留已确认的内存上限；严重内存或温度压力仍安全停止。"))
                    Text(L10n.tr("目标磁盘仅支持 APFS 或 Mac OS 扩展（HFS+）；卷级 Spotlight 索引等系统目录不属于应用数据迁移范围。"))
                    Text(L10n.tr("首次使用只需按系统提示授权已识别目录；后续复用授权，无需手动定位数据文件夹。"))
                    Divider()
                    Button(L10n.tr("打开操作日志")) { showingSafety = false; onOpenLogs() }
                }.font(.callout).padding(16).frame(width: 360)
            }
            }
        }
    }

    private var volumeSummary: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 18)], spacing: 18) {
            ForEach(Array(volumeOverview.overview.volumes.prefix(2))) { volume in
                MacoMetricCard(title: volume.isInternal == true ? "内置可用" : volume.isInternal == false ? "外置可用" : "可用空间",
                    value: OverviewViewModel.storageString(volume.space.available),
                    detail: volume.name + " · " + (volume.format ?? "—"), symbol: volume.isInternal == true ? "internaldrive" : "externaldrive",
                    color: volume.isInternal == true ? MacoPalette.accent : MacoPalette.success, compact: true)
            }
            MacoMetricCard(title: "已选择项目", value: String(model.selectedCandidates.count),
                detail: L10n.tr("逻辑容量不等于可释放空间；外置空间需求以迁移方案为准。"), symbol: "checkmark.circle", compact: true)
        }
    }

    private var selectionSummary: some View {
        Group {
            if model.selectedCandidates.count > 1 {
                Text(L10n.format("已选择 %d 个可迁移项目", model.selectedCandidates.count))
            } else if let sdk = externalSDKSelection {
                Text(L10n.format("已选择：%@", sdk.title))
            } else if let candidate = model.selectedCandidate {
                Text(L10n.format("已选择：%@", candidate.title))
            } else { Text(L10n.tr("从表格选择要迁移的项目；⌘ / Shift 可多选。")) }
        }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }

    private func recordExpansion(_ record: MigrationRecord) -> Binding<Bool> {
        Binding(get: { expandedRecords[record.id] ?? (!record.phase.isFinished || record.phase == .vendorBackupReady || record.awaitingApplicationValidation == true || (record.originalCleanupStarted == true && !record.originalRemoved)) },
                set: { expandedRecords[record.id] = $0 })
    }


}

/// Progress has its own observable state so a counter tick does not rebuild the application list.
struct MigrationProgressTile: View {
    @ObservedObject var state: MigrationProgressModel
    let fallback: String?
    let showCancel: Bool
    let canCancel: Bool
    var isPaused = false
    var restoring = false
    var mode: MigrationProgressDisplayMode = .detailed
    var showsWorkflow = true
    var showsOverall = true
    let cancel: () -> Void
    private var barStatus: TaskProgressStatus {
        if isPaused { return .paused }
        if state.value?.waitingForResources == true { return .waiting }
        if let nodes = state.value?.workflow?.nodes, !nodes.contains(where: { [.running, .waiting].contains($0.status) }) {
            if nodes.contains(where: { $0.status == .failed }) { return .failed }
            if nodes.contains(where: { $0.status == .confirmation }) { return .confirmation }
        }
        if let fraction = state.value?.overallFraction, fraction.isFinite, fraction >= 1 { return .completed }
        return .active
    }
    private var stageID: String {
        "\(state.value?.stageIndex ?? -1):\(state.value?.stage ?? fallback ?? "")"
    }
    var body: some View {
        DebugComponentBoundary("MigrationProgressTile") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(state.value?.waitingForResources == true ? L10n.tr("系统繁忙，正在等待资源")
                         : L10n.tr(state.value?.stage ?? fallback ?? "正在检查迁移条件"))
                        .font(.callout.weight(.medium))
                    Spacer()
                    if showCancel { Button(L10n.tr("取消迁移"), action: cancel).disabled(!canCancel) }
                }
                if let value = state.value, value.workflow == nil, let index = value.stageIndex, let stages = value.stages {
                    Text(L10n.format("当前阶段 %@ / %@：%@", String(index + 1), String(stages.count), L10n.tr(stages.indices.contains(index) ? stages[index] : value.stage)))
                        .font(.caption)
                    TaskProgressBar(title: L10n.tr("本阶段"), fraction: value.stageFraction,
                        status: barStatus, operationID: stageID)

                }
                if showsWorkflow, let workflow = state.value?.resolvedWorkflow {
                    MigrationWorkflowView(workflow: workflow, paused: isPaused, mode: mode)
                }
                if !showsWorkflow {
                    TaskProgressBar(title: L10n.tr("本阶段"), fraction: state.value?.stageFraction,
                        status: barStatus, operationID: stageID)
                }
                if showsOverall {
                    TaskProgressBar(title: L10n.tr("总进度"), fraction: state.value?.overallFraction,
                        status: barStatus, operationID: restoring ? "restore" : "migration")
                }
                if mode == .detailed, let value = state.value {
                    if value.toolCommand == true {
                        Text(L10n.tr("工具命令不提供逐文件进度，正在等待命令完成；可暂停或取消。"))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                    HStack {
                        Text(value.totalFiles.map { L10n.format("文件：%@ / %@", String(value.completedFiles), String($0)) }
                             ?? (value.stage == "正在扫描数据" ? L10n.format("已发现 %@ 个文件", String(value.completedFiles))
                                 : (value.completedFiles > 0 ? L10n.format("已处理 %@ 个文件", String(value.completedFiles)) : L10n.tr("文件数量将在逐文件校验时更新"))))
                        Spacer()
                        Text(value.totalBytes.map { L10n.format("数据：%@ / %@", bytes(value.completedBytes), bytes($0)) }
                             ?? L10n.format("已处理 %@", bytes(value.completedBytes)))
                    }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                if mode == .detailed {
                    Text(L10n.tr(restoring ? "恢复百分比为阶段估算；内置副本校验及原路径切换完成后才显示完成。" : "百分比为阶段估算；校验与释放内置空间完成后才显示完成。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
}


/// The engine stays in its view model; this workspace only arranges queue, graph and stage detail.
struct MigrationExecutionPanel: View {
    @ObservedObject var storage: StorageMigrationViewModel
    @ObservedObject private var progress: MigrationProgressModel
    var restoring = false
    var showsTitle = true
    @AppStorage("migration.execution.displayMode") private var mode: MigrationProgressDisplayMode = .overview
    init(storage: StorageMigrationViewModel, restoring: Bool = false, showsTitle: Bool = true) {
        self.storage = storage; self.restoring = restoring; self.showsTitle = showsTitle
        self.progress = storage.progressState
    }
    private var hasQueue: Bool { !restoring && storage.batchQueue.count > 1 }
    var body: some View {
        DebugComponentBoundary("MigrationExecutionPanel") {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 18) {
                    if showsTitle { Text(L10n.tr(restoring ? "正在恢复到内置磁盘" : "正在执行迁移")).font(.title2.weight(.medium)) }
                    Spacer(minLength: 0)
                    Picker(L10n.tr("显示模式"), selection: $mode) {
                        ForEach(MigrationProgressDisplayMode.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 170).accessibilityLabel(L10n.tr("显示模式"))
                }
                TaskProgressBar(title: L10n.tr(hasQueue ? "批次进度" : "总进度"),
                    fraction: hasQueue ? MigrationBatchSnapshot.fraction(items: storage.batchQueue, phase: storage.batchPhase, current: progress.value?.overallFraction) : progress.value?.overallFraction,
                    status: storage.isPaused ? .paused : progress.value?.waitingForResources == true ? .waiting : .active,
                    operationID: restoring ? "restore" : "migration").macoCard(padding: 16)
                GeometryReader { geometry in
                    if geometry.size.width >= 1040 {
                        HStack(alignment: .top, spacing: 18) {
                            if hasQueue { queueSidebar.frame(width: 220) }
                            flowCanvas(height: max(220, geometry.size.height - 180))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            ScrollView { stageDetails }.frame(width: 260).macoCard(padding: 16)
                        }
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 18) {
                                if hasQueue { MigrationBatchQueueView(storage: storage, mode: mode).macoCard(padding: 14) }
                                flowCanvas(height: 290)
                                stageDetails.macoCard()
                            }
                        }
                    }
                }
                HStack(spacing: 10) {
                    Button(L10n.tr(restoring ? (storage.isPaused ? "继续恢复" : "暂停恢复") : (storage.isPaused ? "继续迁移" : "暂停迁移"))) { storage.togglePause() }
                        .disabled(!storage.canPause)
                    Button(L10n.tr("操作日志")) { storage.openLog() }
                    Spacer()
                    if storage.isPaused { MacoStatusBadge(title: L10n.tr("已暂停"), color: MacoPalette.warning, symbol: "pause.circle") }
                    Button(L10n.tr(restoring ? "取消恢复" : "取消迁移")) { storage.cancel() }.disabled(!storage.canCancel)
                }.padding(14).background(MacoPalette.surface, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }
    private var queueSidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("批量任务队列")).font(.headline)
            Text(L10n.format("已完成 %d/%d 个项目", storage.batchQueue.filter { $0.state == .completed }.count, storage.batchQueue.count))
                .font(.caption).foregroundStyle(MacoPalette.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(storage.batchQueue) { item in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(item.title).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                            Text(item.logicalBytes.map { (item.capacityEstimated == true ? "≥ " : "") + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? L10n.tr("容量待统计"))
                                .font(.caption.monospacedDigit()).foregroundStyle(MacoPalette.secondary)
                            MacoStatusBadge(title: item.state.title, color: item.state == .completed ? MacoPalette.success : item.state == .running ? MacoPalette.accent : MacoPalette.warning,
                                            symbol: item.state.symbol)
                            if mode == .detailed {
                                Text(item.source).font(.caption2).foregroundStyle(MacoPalette.secondary).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                                if let message = item.message { Text(message).font(.caption).foregroundStyle(MacoPalette.warning).textSelection(.enabled) }
                            }
                        }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
                            .background(item.state == .running ? MacoPalette.accent.opacity(0.08) : MacoPalette.canvas,
                                        in: RoundedRectangle(cornerRadius: 12))
                            .help(item.source + (item.message.map { "\n" + $0 } ?? ""))
                    }
                }
            }
        }.macoCard(padding: 16).frame(maxHeight: .infinity, alignment: .topLeading)
    }
    private func flowCanvas(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let record = storage.active {
                HStack {
                    Text(record.request.application.name).font(.headline)
                    Spacer()
                    if let size = record.sourceBytes { Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).font(.callout.monospacedDigit()) }
                }
            }
            if let workflow = progress.value?.resolvedWorkflow {
                MigrationWorkflowView(workflow: workflow, paused: storage.isPaused, mode: mode, viewportHeight: height)
            } else {
                MacoEmptyState(title: "正在检查迁移条件", detail: "检查完成后显示执行阶段。", symbol: "arrow.triangle.2.circlepath")
            }
        }.macoCard()
    }
    private var stageDetails: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.tr("当前阶段")).font(.headline)
            if !restoring, let status = storage.batchStatus { Text(status).font(.caption).foregroundStyle(MacoPalette.secondary) }
            MigrationProgressTile(state: storage.progressState,
                fallback: storage.active?.phase.title ?? L10n.tr(restoring ? "正在检查恢复条件" : "正在检查迁移条件"),
                showCancel: false, canCancel: false, isPaused: storage.isPaused, restoring: restoring, mode: mode,
                showsWorkflow: false, showsOverall: false) {}
            if mode == .detailed, let record = storage.active { MigrationExecutionDetails(record: record, restoring: restoring) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MigrationExecutionDetails: View {
    let record: MigrationRecord
    var restoring = false
    var body: some View {
        DebugComponentBoundary("MigrationExecutionDetails") {
            GroupBox(L10n.tr("任务详情")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.format("程序：%@", record.request.application.name)).fontWeight(.medium)
                    Text(L10n.format("来源：%@", restoring ? record.destination.path : record.source.path))
                    Text(L10n.format("目标位置：%@", restoring ? record.source.path : record.destination.path))
                    if record.externalSDK == nil { Text(L10n.format("迁移前备份：%@", record.backup.path)) }
                    else { Text(L10n.format("配置备份位置：%@", record.transaction.appendingPathComponent("configuration-backup").path)) }
                    Text(L10n.tr(record.request.transferMethod.titleKey))
                    if let policy = record.request.performancePolicy { Text(policy.summary) }
                    if record.request.transferMethod == .sevenZip {
                        Text(L10n.format("分包大小：%@", record.request.archiveVolume.title))
                        Text(L10n.format("7z 分包：%@.001（恢复时需要整组分包）", record.archiveBase.path))
                    }
                    Text(L10n.format("任务标识：%@", record.id.uuidString)).foregroundStyle(.secondary)
                    if let message = record.message { Text(message).foregroundStyle(.orange) }
                }.font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(6).textSelection(.enabled)
            }
        }
    }
}

struct MigrationReviewSheet: View {
    @ObservedObject var storage: StorageMigrationViewModel
    @ObservedObject var review: MigrationReviewModel
    let close: () -> Void
    @State private var executionStarted = false
    var body: some View {
        DebugComponentBoundary("MigrationReviewSheet") {
            Group {
                if executionStarted || (storage.errorMessage != nil && !storage.isBusy) {
                    VStack(alignment: .leading, spacing: 14) {
                        if storage.isBusy {
                            MigrationExecutionPanel(storage: storage)
                        } else {
                            MigrationResultPage(storage: storage, close: close, recheck: {
                                executionStarted = false
                                storage.errorMessage = nil
                                review.restartChecks()
                                storage.prepare(commonOnly: true)
                            })
                        }
                    }.macoSheet().frame(minWidth: 680, idealWidth: 800, minHeight: 560, idealHeight: 700)
                } else {
                    VStack(spacing: 0) {
                        if storage.isBusy && storage.batchQueue.count > 1 {
                            MigrationBatchQueueView(storage: storage, mode: .overview).padding([.horizontal, .top], 20)
                        }
                    MigrationReviewWizardView(review: review, checkingPlan: storage.isBusy, currentRevision: storage.reviewRevision,
                                      processInspection: storage.processInspection,
                                      progress: storage.progressState, checkCommon: {
                guard !storage.isBusy else { return }
                review.invalidateCommonCheck()
                storage.transferMethod = review.method
                storage.archiveVolume = review.archiveVolume
                storage.prepare(commonOnly: true)
            }, checkTransfer: {
                storage.updateTransfer(method: review.method, volume: review.archiveVolume)
            }, cancelCheck: { storage.cancel() }, close: close, start: {
                guard review.canStart(currentRevision: storage.reviewRevision, checking: storage.isBusy) else { return }
                if storage.startReviewedMigration(revision: review.revision) { executionStarted = true }
            },
                                      performanceReport: storage.performanceReport, performanceNotice: storage.performanceNotice,
               testPerformance: { storage.refreshPerformance() })
                    }
                }
            }

        }
    }
}

/// Keep the last execution graph on success/failure result pages, including recovery.
private struct MigrationResultWorkflow: View {
    @ObservedObject var state: MigrationProgressModel
    let failed: Bool
    var body: some View {
        DebugComponentBoundary("MigrationResultWorkflow") {
            if let workflow = state.value?.resolvedWorkflow {
                MigrationWorkflowView(workflow: failed ? workflow.stoppingActiveNodes() : workflow, mode: .detailed)
            }
        }
    }
}

struct MigrationResultPage: View {
    @ObservedObject var storage: StorageMigrationViewModel
    let close: () -> Void
    let recheck: (() -> Void)?
    @State private var applicationValidated = false
    var body: some View {
        DebugComponentBoundary("MigrationResultPage") {
            let result = MigrationExecutionResult(record: storage.active, error: storage.errorMessage)
            VStack(alignment: .leading, spacing: 14) {
                MacoSheetHeader(title: "迁移结果", subtitle: "结果与处理建议会保留，完成验证后再释放内置原件。", symbol: "checkmark.seal")
                let batchSuccess = storage.batchQueue.count > 1 && storage.batchQueue.allSatisfy { $0.state == .completed }
                Label(batchSuccess ? L10n.tr("批量迁移已完成") : result.title, systemImage: batchSuccess || !result.needsAttention || result.awaitingApplicationValidation ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.headline).foregroundStyle(result.awaitingApplicationValidation ? Color.blue : batchSuccess || !result.needsAttention ? Color.green : Color.orange)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if storage.batchQueue.count > 1 { MigrationBatchQueueView(storage: storage) }
                        if let record = storage.active {
                            Text(record.phase.title).font(.callout.weight(.medium))
                            Text(L10n.format("来源：%@", record.source.path))
                            Text(L10n.format("目标磁盘：%@", record.request.targetRoot.path))
                        }
                        MigrationResultWorkflow(state: storage.progressState, failed: result.needsAttention && !result.awaitingApplicationValidation)
                        if let message = result.message {
                            Text(L10n.tr(result.awaitingApplicationValidation ? "下一步" : "原因与处理建议")).font(.headline)
                            Text(message).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if result.awaitingApplicationValidation, let record = storage.active {
                            Text(L10n.tr("内置原件仍保留，尚未释放对应空间。完成应用验证后，请勾选确认，再开始清理。"))
                                .foregroundStyle(.secondary)
                            if !record.request.application.path.isEmpty {
                                Button(L10n.tr("重新打开应用")) { storage.reopenApplication(record) }
                            }
                            Toggle(L10n.tr("我已按以上要求完成应用验证。"), isOn: $applicationValidated)
                                .toggleStyle(.checkbox)
                        } else if result.canResumeCleanup {
                            Text(L10n.tr("外置运行数据与独立备份继续保留。修复原因后可继续清理剩余内置原件，无需重新迁移。"))
                                .foregroundStyle(.secondary)
                        } else if result.requiresRecheck && !batchSuccess {
                            Text(L10n.tr("请处理未解除的问题后重新检查。结果会保留在此页面，不会自动重复结束进程或重试迁移。"))
                                .foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                Divider()
                HStack {
                    Button(L10n.tr("关闭窗口"), action: close)
                    Button(L10n.tr("操作日志")) { storage.openLog() }
                    Spacer()
                    if result.awaitingApplicationValidation, let record = storage.active {
                        Button(L10n.tr(record.request.profile.validationActionKey)) {
                            guard applicationValidated else { return }
                            applicationValidated = false
                            storage.confirmApplicationValidation(record)
                        }.buttonStyle(MacoButtonStyle(prominent: true)).disabled(!applicationValidated || storage.isBusy)
                    } else if result.canResumeCleanup, let record = storage.active {
                        Button(L10n.tr("继续清理内置原件")) { storage.resume(record) }
                            .buttonStyle(MacoButtonStyle(prominent: true)).disabled(storage.isBusy)
                    } else if result.requiresRecheck, let recheck {
                        Button(L10n.tr("重新检查"), action: recheck).buttonStyle(MacoButtonStyle(prominent: true))
                            .disabled(storage.isScanning || !storage.canPrepare)
                    }
                }
            }
            .onChange(of: storage.active?.id) { _ in applicationValidated = false }
        }
    }
}


/// Recovery owns its review, approval, progress and result rather than the migration wizard.
struct MigrationRestoreSheet: View {
    @ObservedObject var storage: StorageMigrationViewModel
    @ObservedObject var review: MigrationRestoreReviewModel
    let close: () -> Void
    var body: some View {
        DebugComponentBoundary("MigrationRestoreSheet") {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.tr(review.started ? (storage.isBusy ? "正在恢复到内置磁盘" : "恢复结果") : "恢复到内置磁盘"))
                    .font(.title2.bold())
                if review.started {
                    if storage.isBusy {
                        MigrationExecutionPanel(storage: storage, restoring: true, showsTitle: false)
                    } else {
                        Label(L10n.tr(storage.errorMessage == nil && storage.active?.phase == .restored ? "恢复完成" : "恢复未完成"),
                              systemImage: storage.errorMessage == nil && storage.active?.phase == .restored ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                paths
                                MigrationResultWorkflow(state: storage.progressState, failed: storage.errorMessage != nil)
                                Text(storage.errorMessage ?? storage.active?.message ?? L10n.tr("请查看操作日志确认恢复状态。"))
                            }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }
                        HStack {
                            Button(L10n.tr("关闭窗口"), action: close)
                            Button(L10n.tr("操作日志")) { storage.openLog() }
                        }
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            paths
                            Text(L10n.tr(review.record.externalSDK == nil ? "从外置当前数据恢复，包含迁移后的修改；不使用旧备份覆盖。先复制并校验内置副本，再将原路径链接切换为真实目录。外置数据及迁移前备份均保留。" : "将已有外置 SDK 复制并校验到标准内置位置，保留外置原数据；备份并更新终端 SDK 路径。请重新打开终端和 IDE，项目内单独指定的 SDK 路径需另行核对。"))
                            Text(L10n.tr("恢复前请保存工作并停止相关任务。检查会核对磁盘身份、原路径链接、实际占用及当前数据；执行前仍会复核。"))
                                .font(.callout).foregroundStyle(.secondary)
                            if let plan = review.plan {
                                Text(L10n.format("当前数据：%@；文件与链接：%@", bytes(plan.bytes), String(plan.files)))
                                Text(L10n.format("内置至少需要 %@；当前可用 %@", bytes(plan.requiredBytes), bytes(plan.availableBytes)))
                                Label(L10n.tr("恢复检查通过"), systemImage: "checkmark.circle")
                            }
                            if let error = review.error {
                                Text(error).foregroundStyle(.orange).textSelection(.enabled)
                                if review.record.externalSDK != nil && error.localizedCaseInsensitiveContains("adb") {
                                    Text(L10n.tr("停止 ADB 会断开设备调试连接，不会删除模拟器或设备数据。")) .font(.caption).foregroundStyle(.secondary)
                                    Button(L10n.tr("停止 ADB 服务并重新检查")) { Task { await review.stopADB(storage: storage) } }.disabled(review.checking)
                                }
                            }
                            if review.checking {
                                MigrationProgressTile(state: review.progressState, fallback: L10n.tr("正在检查恢复条件"),
                                    showCancel: false, canCancel: false, restoring: true) {}
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Divider()
                    Toggle(L10n.tr("我已保存工作并停止相关任务，确认恢复到内置磁盘并保留外置副本。"), isOn: $review.acknowledged)
                        .toggleStyle(.checkbox).disabled(review.plan == nil || review.checking)
                    HStack {
                        Button(L10n.tr("关闭窗口"), action: close).disabled(review.checking)
                        if review.checking { Button(L10n.tr("取消检查")) { review.cancelCheck() } }
                        else { Button(L10n.tr("检查恢复条件")) { Task { await review.check(storage: storage) } } }
                        Spacer()
                        Button(L10n.tr("开始恢复")) { review.start(storage: storage) }
                            .buttonStyle(MacoButtonStyle(prominent: true)).disabled(!review.canStart || storage.isBusy)
                    }
                }
            }.macoSheet().frame(minWidth: 680, idealWidth: 800, minHeight: 560, idealHeight: 700)

        }
    }
    private var paths: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.tr(review.record.request.profile.titleKey)).font(.headline)
            Text(L10n.format("外置当前数据：%@", review.record.destination.path))
            Text(L10n.format("内置恢复位置：%@", review.record.source.path))
            if review.record.externalSDK == nil {
                Text(L10n.format("保留的迁移前备份：%@", review.record.backup.path)).font(.caption).foregroundStyle(.secondary)
            } else {
                Text(L10n.format("配置备份位置：%@", review.record.transaction.appendingPathComponent("configuration-backup").path)).font(.caption).foregroundStyle(.secondary)
            }
        }.textSelection(.enabled)
    }
    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
}

struct MigrationSetupView: View {
    @ObservedObject var model: StorageMigrationViewModel
    let openReview: () -> Void
    let close: () -> Void
    var body: some View {
        DebugComponentBoundary("MigrationSetupView") {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.tr("迁移设置")).font(.title2.bold())
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if model.advanced { manualSelection }
                        else {
                            Text(L10n.format("已选择 %d 个可迁移项目", model.selectedCandidates.count)).font(.caption).foregroundStyle(.secondary)
                            ForEach(model.selectedCandidates) { candidate in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(candidate.title).font(.headline)
                                    Text(candidate.sourcePath).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }
                            Divider()
                            targetDiskPicker
                            if model.disks.isEmpty {
                                Text(L10n.tr("请连接 APFS 或 Mac OS 扩展（HFS+）格式的可写外置磁盘，再重新扫描。"))
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            Button(L10n.tr("重新扫描")) { model.scan() }.disabled(model.isScanning)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                HStack {
                    Button(L10n.tr("关闭窗口")) { close() }
                    Spacer()
                    Button(L10n.tr("检查迁移方案")) { openReview() }
                        .buttonStyle(MacoButtonStyle(prominent: true)).disabled(!model.canPrepare || model.isScanning)
                }
            }.macoSheet().frame(minWidth: 680, idealWidth: 800, minHeight: 440, idealHeight: 520)
        }
    }

    private var targetDiskPicker: some View {
        HStack(spacing: 8) {
            Text(L10n.tr("目标磁盘")).foregroundStyle(.secondary)
            Picker(L10n.tr("目标外置磁盘"), selection: $model.selectedDiskID) {
                Text(L10n.tr("请选择外置磁盘")).tag("")
                ForEach(model.disks) { disk in
                    Text(L10n.format("%@ · %@ · 可用 %@", disk.name, disk.formatTitle, bytes(disk.available))).tag(disk.id)
                }
            }
            .labelsHidden().pickerStyle(.menu).frame(width: 280)
            .disabled(model.isBusy || model.isScanning)
        }.fixedSize(horizontal: true, vertical: false)
    }

    private var manualSelection: some View {
        GroupBox(L10n.tr("手动指定迁移内容")) {
            VStack(alignment: .leading, spacing: 12) {
                selectionRow("应用", value: model.application?.name) { model.chooseApplication() }
                selectionRow("数据所在目录", value: model.sourceParent?.path) { model.chooseSourceParent() }
                if !model.directories.isEmpty {
                    Picker(L10n.tr("数据文件夹"), selection: $model.directoryName) {
                        Text(L10n.tr("请选择数据文件夹")).tag("")
                        ForEach(model.directories, id: \.self) { Text($0).tag($0) }
                    }.pickerStyle(.menu).frame(maxWidth: 360, alignment: .leading)
                }
                selectionRow("外置目标目录", value: model.targetRoot?.path) { model.chooseTarget() }
                Text(L10n.tr("只选择与该应用对应的数据子目录。系统目录、应用程序包、沙盒容器及云盘目录不支持通用迁移。"))
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(8)
        }
    }

    private func selectionRow(_ title: String, value: String?, action: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.tr(title)).font(.headline)
                Text(value ?? L10n.tr("尚未选择")).font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
            }
            Spacer()
            Button(L10n.tr("选择…"), action: action).disabled(model.isBusy)
        }
    }
    private func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }
}


/// Read-only guidance; Xcode owns its preferences and the user chooses each destination.
private struct XcodeStorageGuideView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(L10n.tr("Xcode 官方路径设置指南")).font(.title2.bold())
                Spacer()
                Button(L10n.tr("完成")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L10n.tr("DerivedData 和 Archives 可优先使用 Xcode 自带的位置设置，减少对目录链接的依赖。"))
                    Text(L10n.tr("准备：连接外置磁盘，结束构建与归档，然后打开 Xcode → Settings（旧版本为 Preferences）→ Locations。"))
                    GroupBox("DerivedData") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("~/Library/Developer/Xcode/DerivedData").font(.caption.monospaced())
                            Text(L10n.tr("将 Derived Data 设为 Custom，用文件夹按钮选择外置目录，例如 /Volumes/WD_BLACK/Xcode/DerivedData。重新构建项目，确认该目录产生新文件。"))
                            Text(L10n.tr("这是可重建的索引与构建产物。修改设置不会自动搬走旧数据；确认新位置可用后，再清理旧缓存，首次构建会重新生成。"))
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                    }
                    GroupBox("Archives") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("~/Library/Developer/Xcode/Archives").font(.caption.monospaced())
                            Text(L10n.tr("将 Archives 设为 Custom，选择外置目录，例如 /Volumes/WD_BLACK/Xcode/Archives。旧归档需另行复制，保留日期目录结构；不要把归档当作可重建缓存删除。"))
                            Text(L10n.tr("在 Window → Organizer 中验证旧归档可见，并打开 .xcarchive 检查包与 dSYM；再创建一次新归档，确认写入新位置后才处理原件。"))
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                    }
                    Text(L10n.tr("撤销：在 Locations 中选择 Default。外置磁盘未连接时先恢复可用路径。项目或命令行的显式构建参数可能覆盖全局位置，需分别验证。"))
                    Text(L10n.tr("本指南只适用于这两个 Xcode 位置，不代表整个 Library/Developer 或 CoreSimulator 目录都适合迁移。"))
                        .font(.callout).foregroundStyle(.secondary)
                    Link(L10n.tr("查看 Apple 官方说明"), destination: URL(string: "https://help.apple.com/xcode/mac/current/en.lproj/deva52afe8a4.html")!)
                }.textSelection(.enabled)
            }
        }.padding(20).frame(width: 660, height: 620)
    }
}
