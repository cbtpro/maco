import SwiftUI

@MainActor
struct BackgroundMigrationTasksView: View {
    @StateObject private var model: BackgroundMigrationTasksViewModel
    init(model: BackgroundMigrationTasksViewModel? = nil) {
        let value = model ?? BackgroundMigrationTasksViewModel()
        _model = StateObject(wrappedValue: value)
    }
    var body: some View {
        DebugComponentBoundary("BackgroundMigrationTasksView") {
            GeometryReader { geometry in
                ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    MacoPageHeader(title: "后台迁移任务", subtitle: "每 2 秒自动更新；仅查看，不会暂停、取消、重试或修改迁移任务。") {
                        HStack(spacing: 8) {
                            MacoStatusBadge(title: L10n.tr("只读"), color: MacoPalette.accent)
                            Button(L10n.tr("刷新")) { Task { await model.refresh() } }.disabled(model.loading)
                        }
                    }
                    HStack(spacing: 12) {
                        MacoMetricCard(title: "全部任务", value: String(model.tasks.count), compact: true)
                        MacoMetricCard(title: "未结束任务", value: String(model.tasks.filter { !$0.record.phase.isFinished }.count), color: MacoPalette.warning, compact: true)
                        MacoMetricCard(title: "已结束任务", value: String(model.tasks.filter { $0.record.phase.isFinished }.count), color: MacoPalette.success, compact: true)
                    }
                    HStack {
                        Toggle(L10n.tr("隐藏已结束任务"), isOn: $model.onlyUnfinished).toggleStyle(.checkbox)
                        Spacer()
                        if let date = model.updatedAt {
                            Text(L10n.tr("最近任务更新") + " · " + date.formatted(date: .omitted, time: .standard))
                                .font(.caption.monospacedDigit()).foregroundStyle(MacoPalette.secondary)
                        }
                    }
                    if !model.issues.isEmpty { MacoNotice(text: model.issues.joined(separator: "\n"), color: MacoPalette.warning) }
                    Table(model.rows, selection: $model.selectedID) {
                        TableColumn(L10n.tr("项目"), value: \.title).width(min: 120, ideal: 180)
                        TableColumn(L10n.tr("状态")) { task in
                            MacoStatusBadge(title: task.state, color: task.status == .failed ? MacoPalette.danger : task.status == .completed ? MacoPalette.success : MacoPalette.accent)
                        }.width(min: 110, ideal: 160)
                        TableColumn(L10n.tr("当前阶段")) { task in Text(L10n.tr(task.progress?.stage ?? task.record.phase.title)) }.width(min: 140, ideal: 230)
                        TableColumn(L10n.tr("传输方式"), value: \.method).width(min: 100, ideal: 140)
                        TableColumn(L10n.tr("存储大小"), value: \.size).width(min: 85, ideal: 100)
                    }.macoTable().frame(height: max(120, min(260, geometry.size.height * 0.3)))
                        .overlay { if model.rows.isEmpty { MacoEmptyState(title: "暂无后台迁移任务", symbol: "tray") } }
                    ScrollView {
                        if let task = model.selected { details(task).macoCard() }
                    }.frame(height: max(180, geometry.size.height * 0.36))
                }.padding(24).frame(maxWidth: .infinity, alignment: .topLeading).background(MacoPalette.canvas)
                }
            }
        }.task { await model.observe() }
            .onChange(of: model.onlyUnfinished) { _ in model.selectVisibleRow() }
    }

    private func details(_ task: BackgroundMigrationTask) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text(task.title).font(.title3.weight(.medium)); Spacer(); MacoStatusBadge(title: task.state, color: MacoPalette.accent) }
            if let message = task.record.message, !message.isEmpty {
                GroupBox(L10n.tr("任务说明与结果")) { Text(message).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
            }
            TaskProgressBar(title: L10n.tr("本阶段"), fraction: task.progress?.stageFraction, status: task.status,
                operationID: task.id.uuidString + ":" + String(task.progress?.stageIndex ?? -1))
            TaskProgressBar(title: L10n.tr("总进度"), fraction: task.progress?.overallFraction, status: task.status, operationID: task.id.uuidString)
            if let progress = task.progress {
                Text(L10n.tr(progress.stage)).font(.callout)
                Text(L10n.format("本阶段已处理：%@ · %@ 个文件", ByteCountFormatter.string(fromByteCount: progress.completedBytes, countStyle: .file), String(progress.completedFiles)))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                row("来源目录", task.record.source.path)
                row("目标目录", task.record.destination.path)
                row("传输方式", task.method)
                row("存储大小", task.size)
                row("任务编号", task.id.uuidString)
                row("开始时间", task.record.createdAt.formatted(date: .abbreviated, time: .standard))
                row("内置原件", L10n.tr(task.record.originalRemoved ? "已释放内置原件" : "内置原件保留"))
            }.font(.caption).textSelection(.enabled)
            if let date = task.updatedAt {
                Text(L10n.tr("最近任务更新") + "：" + date.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
            }
            if !task.live && !task.record.phase.isFinished && task.record.isPaused != true {
                MacoNotice(text: "近期没有实时进度，任务可能正在等待或已经中断；此页面不会自动恢复任务。", color: MacoPalette.warning)
            }
            if let stages = task.progress?.stages {
                GroupBox(L10n.tr("迁移阶段")) {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(Array(stages.enumerated()), id: \.offset) { index, stage in
                            HStack {
                                Image(systemName: index < (task.progress?.stageIndex ?? 0) ? "checkmark.circle" : (index == task.progress?.stageIndex ? "circle.inset.filled" : "circle"))
                                Text(L10n.tr(stage))
                            }.foregroundStyle(index == task.progress?.stageIndex ? Color.accentColor : Color.secondary)
                        }
                    }.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 12)
            .debugComponent("BackgroundMigrationTasksView.details")
    }
    private func row(_ title: String, _ value: String) -> some View {
        GridRow { Text(L10n.tr(title)).foregroundStyle(.secondary); Text(value).frame(maxWidth: .infinity, alignment: .leading) }
    }
}
