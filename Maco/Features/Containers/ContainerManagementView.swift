import SwiftUI

struct ContainerManagementView: View {
    @StateObject private var model: ContainerViewModel
    init(model: ContainerViewModel? = nil) { _model = StateObject(wrappedValue: model ?? ContainerViewModel()) }
    var body: some View {
        DebugComponentBoundary("ContainerManagementView") {
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        header
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 22) { environmentSummary }
                            VStack(alignment: .leading, spacing: 10) { environmentSummary }
                        }.font(.callout).macoCard(padding: 14)
                        HStack(spacing: 10) {
                            Label(L10n.tr(model.connectionState.titleKey), systemImage: model.connectionState == .ready ? "checkmark.circle.fill" : "network")
                                .foregroundStyle(model.connectionState == .ready ? Color.green : Color.secondary)
                            Spacer()
                            if let checked = model.connectionCheckedAt { Text(checked.formatted(date: .omitted, time: .standard)).foregroundStyle(.secondary) }
                            Button(L10n.tr("检测状态")) { Task { await model.discover(); await model.refresh(detectConnection: true) } }.disabled(model.busy)
                        }.font(.callout).macoCard(padding: 14)
                        #if MACO_APP_STORE
                        HStack {
                            Button(L10n.tr("授权容器配置目录")) { Task { await model.authorizeConfigurationDirectory() } }.disabled(model.busy)
                            Text(L10n.tr("外置盘上的客户端可在磁盘管理中授权其所在磁盘。"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        #endif
                        if model.connectionState == .unavailable || model.connectionState == .notRunning {
                            Text(L10n.tr("请先打开 Docker Desktop 或 OrbStack，等待引擎就绪后重新检测。Maco 不会自动启动引擎。"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if model.connectionState == .sandboxDenied {
                            Text(L10n.tr("本地套接字连接被 macOS 拒绝。这与引擎是否启动是两种情况；目录授权不一定能解除沙盒连接限制。"))
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if let error = model.error { Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
                        if let message = model.environment?.message { Text(message).font(.caption).foregroundStyle(.secondary) }
                        Picker(L10n.tr("容器管理页面"), selection: $model.page) {
                            Text(L10n.tr("容器")).tag("containers")
                            Text(L10n.tr("项目")).tag("projects")
                            Text(L10n.tr("空间分析")).tag("space")
                            Text(L10n.tr("操作任务")).tag("jobs")
                        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 420)
                        if model.page == "space" { spacePage.frame(height: max(300, geometry.size.height - 320)) }
                        else if model.page == "jobs" { jobsPage.frame(height: max(300, geometry.size.height - 320)) }
                        else {
                            MacoFlowLayout(spacing: 10) {
                                TextField(L10n.tr("搜索名称、项目、镜像或端口"), text: $model.query).textFieldStyle(.roundedBorder).frame(width: 260)
                                Toggle(L10n.tr("仅显示异常"), isOn: $model.onlyIssues).toggleStyle(.checkbox)
                                if model.page == "containers" { actionButtons(project: nil) }
                            }
                            if model.page == "projects" { projectTable.frame(height: max(220, geometry.size.height - 360)) }
                            else {
                                containerTable.frame(height: max(220, geometry.size.height - (model.focused == nil ? 360 : 670)))
                                if let row = model.focused { detail(row).macoCard(padding: 16).frame(height: max(180, min(300, geometry.size.height * 0.35))) }
                            }
                            if let snapshot = model.snapshot {
                                Text(L10n.format("%@ 个容器 · 更新时间 %@", String(snapshot.containers.count), snapshot.updatedAt.formatted(date: .omitted, time: .standard))).font(.caption).foregroundStyle(.secondary)
                                ForEach(snapshot.warnings, id: \.self) { Text(L10n.tr($0)).font(.caption).foregroundStyle(.orange) }
                            }
                        }
                    }.padding(24)
                }
            }
            .task { await model.observe() }
            .onChange(of: model.environmentID) { _ in Task { await model.refresh() } }
            .onChange(of: model.page) { page in if page == "space" && model.space == nil { Task { await model.inspectSpace() } } }
            .sheet(item: $model.pending) { proposal in confirmation(proposal) }
        }
    }
    @ViewBuilder private var environmentSummary: some View {
        Label(model.environment?.kind ?? L10n.tr("未发现连接"), systemImage: "shippingbox").foregroundStyle(MacoPalette.accent)
        Text(L10n.tr("已加载容器") + " " + (model.snapshot.map { String($0.containers.count) } ?? "—")).monospacedDigit()
        Text(L10n.tr("已选择容器") + " " + String(model.selection.count)).foregroundStyle(MacoPalette.secondary)
    }
    private var header: some View {
        MacoPageHeader(title: "容器管理", subtitle: "按项目管理容器，查看运行状态、日志和空间分析。") {
            MacoFlowLayout(spacing: 10) { engineSelector; automaticRefresh; refreshControls }
        }
    }
    private var engineSelector: some View {
        Picker(L10n.tr("容器环境"), selection: $model.environmentID) {
            if model.environments.isEmpty { Text(L10n.tr("未发现连接")).tag("") }
            ForEach(model.environments) { environment in Text(environment.kind + " · " + environment.name).tag(environment.id) }
        }.labelsHidden().frame(width: 200).disabled(model.busy)
    }
    private var automaticRefresh: some View {
        Toggle(L10n.tr("自动刷新"), isOn: $model.autoRefresh).toggleStyle(.checkbox).fixedSize()
    }
    private var refreshControls: some View {
        HStack(spacing: 10) {
            Button { Task { await model.discover(); await model.refresh() } } label: { Label(L10n.tr("刷新"), systemImage: "arrow.clockwise") }.disabled(model.busy)
            if model.busy { ProgressView().controlSize(.small) }
            Button { model.openEngine() } label: { Image(systemName: "arrow.up.right.square") }.help(L10n.tr("打开引擎")).accessibilityLabel(L10n.tr("打开引擎"))
        }
    }
    private var containerTable: some View {
        Table(model.rows, selection: $model.selection) {
            TableColumn(L10n.tr("名称")) { row in VStack(alignment: .leading) { Text(row.name).fontWeight(.medium); Text(row.service).font(.caption).foregroundStyle(.secondary) } }.width(min: 120, ideal: 180)
            TableColumn(L10n.tr("项目"), value: \.project).width(min: 80, ideal: 120)
            TableColumn(L10n.tr("状态")) { row in VStack(alignment: .leading) { Text(row.state); if let health = row.health { Text(health).font(.caption).foregroundStyle(health == "unhealthy" ? .orange : .secondary) } } }.width(min: 85, ideal: 100)
            TableColumn("CPU") { row in Text(model.metric(row.id)?.cpuPercent.map { String(format: "%.1f%%", $0) } ?? "—").monospacedDigit() }.width(65)
            TableColumn(L10n.tr("内存")) { row in Text(Self.bytes(model.metric(row.id)?.memoryBytes)).monospacedDigit() }.width(85)
            TableColumn(L10n.tr("端口"), value: \.ports).width(min: 90, ideal: 180)
            TableColumn(L10n.tr("镜像"), value: \.image).width(min: 100, ideal: 180)
            TableColumn(L10n.tr("诊断")) { row in Text(row.issues.map(L10n.tr).joined(separator: " · ")).foregroundStyle(.orange) }.width(min: 80, ideal: 140)
        }.macoTable()
    }
    private var projectTable: some View {
        Table(model.projects) {
            TableColumn(L10n.tr("项目"), value: \.id)
            TableColumn(L10n.tr("运行 / 总数")) { project in Text("\(project.running) / \(project.count)") }.width(100)
            TableColumn("CPU") { project in Text(String(format: "%.1f%%", project.cpu)) }.width(80)
            TableColumn(L10n.tr("内存")) { project in Text(Self.bytes(project.memory)) }.width(100)
            TableColumn(L10n.tr("异常")) { project in Text(String(project.issues)) }.width(60)
            TableColumn(L10n.tr("操作")) { project in actionButtons(project: project.id) }.width(220)
        }.macoTable().frame(minHeight: 240)
    }
    private func actionButtons(project: String?) -> some View {
        HStack(spacing: 6) {
            ForEach(ContainerRequest.Lifecycle.allCases, id: \.self) { action in
                Button(L10n.tr(Self.actionTitle(action))) { model.propose(action, project: project) }
                    .disabled(!model.canAct || (project == nil && model.selected.isEmpty))
            }
        }.controlSize(.small)
    }
    private func detail(_ row: ContainerInstance) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            MacoFlowLayout(spacing: 8) {
                Text(row.name).font(.headline).lineLimit(1).frame(maxWidth: 220, alignment: .leading)
                Picker(L10n.tr("容器详情"), selection: $model.detailTab) {
                    Text(L10n.tr("详情与挂载")).tag("info"); Text(L10n.tr("日志")).tag("logs")
                }.labelsHidden().pickerStyle(.segmented).frame(width: 230)
                if model.detailTab == "logs" {
                    TextField(L10n.tr("搜索日志"), text: $model.logQuery).textFieldStyle(.roundedBorder).frame(width: 180)
                    Button(L10n.tr("复制")) { model.copyLogs() }.disabled(model.log == nil)
                    Button(L10n.tr("导出")) { model.exportLogs() }.disabled(model.log == nil)
                    if model.logBusy { ProgressView().controlSize(.small) }
                }
            }
            if model.detailTab == "logs" {
                Text(L10n.tr("最近 1000 行，自动刷新；日志可能包含业务敏感信息。" )).font(.caption).foregroundStyle(.secondary)
                ScrollView { Text(model.visibleLog.isEmpty ? L10n.tr("暂无日志") : model.visibleLog).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .topLeading).padding(8) }.background(MacoPalette.canvas, in: RoundedRectangle(cornerRadius: 10))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(row.status).font(.callout)
                        Text(row.id).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        Text(L10n.format("重启次数：%@", String(row.restartCount ?? 0))).font(.caption)
                        if let metric = model.metric(row.id) { Text("Network IO: \(metric.networkIO) · Block IO: \(metric.blockIO) · PIDs: \(metric.pids)").font(.caption).foregroundStyle(.secondary) }
                        if !row.mounts.isEmpty {
                            Text(L10n.tr("挂载目录")).font(.headline).padding(.top, 4)
                            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                                GridRow { Text(L10n.tr("类型")); Text(L10n.tr("来源")); Text(L10n.tr("目标")); Text(L10n.tr("权限")) }.foregroundStyle(MacoPalette.secondary)
                                ForEach(Array(row.mounts.enumerated()), id: \.offset) { _, mount in
                                    GridRow {
                                        Text(mount.type)
                                        Text(mount.source).lineLimit(2).truncationMode(.middle).help(mount.source)
                                        Text(mount.destination).lineLimit(2).truncationMode(.middle).help(mount.destination)
                                        MacoStatusBadge(title: mount.readOnly ? "RO" : "RW", color: mount.readOnly ? MacoPalette.secondary : MacoPalette.accent)
                                    }
                                }
                            }.font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onChange(of: model.detailTab) { tab in if tab == "logs" { Task { await model.loadLogs() } } }
        .onChange(of: row.id) { _ in if model.detailTab == "logs" { Task { await model.loadLogs() } } }
    }
    private var spacePage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Button(L10n.tr("分析空间")) { Task { await model.inspectSpace() } }.disabled(model.spaceBusy || model.environment?.isLocal != true)
                    Button(L10n.tr("清理预览")) { Task { await model.inspectSpace(preview: true) } }.disabled(model.spaceBusy || model.environment?.isLocal != true)
                    if model.spaceBusy { ProgressView().controlSize(.small) }
                }
                if let report = model.space {
                    ForEach(report.categories) { category in
                        GroupBox(Self.categoryTitle(category.name)) {
                            HStack { Text(L10n.format("总数 %@ · 使用中 %@", String(category.totalCount), String(category.activeCount))); Spacer(); Text(Self.bytes(category.bytes)); Text(L10n.tr("预计可回收") + " " + Self.bytes(category.reclaimableBytes)).foregroundStyle(.secondary) }.padding(5)
                        }
                    }
                    if let image = report.diskImage {
                        GroupBox(L10n.tr("宿主磁盘映像")) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(image.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                Text(L10n.tr("逻辑大小") + " " + Self.bytes(image.logicalBytes) + " · " + L10n.tr("实际占盘") + " " + Self.bytes(image.allocatedBytes))
                                Text(L10n.tr("磁盘映像位置通过引擎官方设置管理。" )).font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(5)
                        }
                    }
                    ForEach(report.notices, id: \.self) { Text(L10n.tr($0)).font(.caption).foregroundStyle(.secondary) }
                }
                if let preview = model.preview {
                    Text(L10n.tr("本版仅预览，不执行删除；所有数据卷保留。" )).font(.headline)
                    Text(L10n.format("保留 %@ 个数据卷", String(preview.retainedVolumeCount))).font(.caption)
                    Table(preview.candidates) {
                        TableColumn(L10n.tr("名称"), value: \.name)
                        TableColumn(L10n.tr("类型"), value: \.category)
                        TableColumn(L10n.tr("原因"), value: \.reason)
                    }.macoTable().frame(height: 220)
                    ForEach(preview.notices, id: \.self) { Text(L10n.tr($0)).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }
    private var jobsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if model.jobs.isEmpty { Text(L10n.tr("暂无容器操作任务")).foregroundStyle(.secondary) }
                ForEach(model.jobs) { job in jobCard(job) }
            }
        }
    }
    private func jobCard(_ job: ContainerJob) -> some View {
        let fraction = Double(job.completed) / Double(max(1, job.containerIDs.count))
        let failed = ["failed", "interrupted"].contains(job.state)
        let status: TaskProgressStatus = job.state == "completed" ? .completed : (failed ? .failed : .active)
        return GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.tr(Self.actionTitle(ContainerRequest.Lifecycle(rawValue: job.action) ?? .stop))).font(.headline)
                    Text(job.state)
                    Spacer()
                    Text(job.createdAt.formatted()).font(.caption)
                }
                TaskProgressBar(title: L10n.tr("任务进度"), fraction: fraction, status: status, operationID: job.id.uuidString)
                ForEach(Array(job.results.enumerated()), id: \.offset) { _, result in resultRow(result) }
                if job.state == "interrupted" { Text(L10n.tr("辅助程序已中断，请核对容器实际状态后重新操作；不会自动重放。")).font(.caption).foregroundStyle(.orange) }
            }.padding(6)
        }
    }
    private func resultRow(_ result: ContainerActionResult) -> some View {
        Label(String(result.containerID.prefix(12)) + " · " + result.message, systemImage: result.succeeded ? "checkmark.circle" : "exclamationmark.triangle")
            .font(.caption).foregroundColor(result.succeeded ? .secondary : .orange)
    }
    private func confirmation(_ proposal: ContainerActionProposal) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            MacoSheetHeader(title: "检视容器操作", subtitle: "仅处理以下选中的容器。", symbol: "shippingbox")
            Text(proposal.environmentName).font(.headline)
            Text(L10n.tr(Self.actionTitle(proposal.action)) + " · " + String(proposal.ids.count) + " " + L10n.tr("个容器"))
            ScrollView { Text(proposal.names.joined(separator: "\n")).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }.frame(maxHeight: 180)
            Text(L10n.tr("停止或重启会中断这些服务；数据卷和容器文件保留。操作会在后台执行，并逐项记录结果。" )).font(.callout).foregroundStyle(.secondary)
            HStack { Spacer(); Button(L10n.tr("取消")) { model.pending = nil }; Button(L10n.tr("确认执行")) { Task { await model.submit() } }.buttonStyle(MacoButtonStyle(prominent: true)) }.macoInspectorFooter()
        }.macoSheet().frame(width: 560)
    }
    static func bytes(_ value: Int64?) -> String { value.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—" }
    static func actionTitle(_ action: ContainerRequest.Lifecycle) -> String { switch action { case .start: return "启动"; case .stop: return "停止"; case .restart: return "重启" } }
    static func categoryTitle(_ name: String) -> String { L10n.tr(["Images":"镜像","Containers":"容器可写层","Local Volumes":"数据卷","Build Cache":"构建缓存"][name] ?? name) }
}
