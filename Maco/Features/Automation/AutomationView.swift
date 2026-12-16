import ServiceManagement
import SwiftUI

struct AutomationView: View {
    @StateObject private var model = AutomationViewModel()
    @State private var kind: ScheduledBackgroundTask.Kind = .diskSpace
    @State private var networkKind: BackgroundNetworkRequest.Kind = .host
    @State private var name = ""
    @State private var address = ""
    @State private var minutes = 5
    @State private var showsLogs = false
    @State private var addingJob = false
    @State private var showingHistory = false
    @State private var selectedResult: UUID?
    var body: some View {
        DebugComponentBoundary("AutomationView") {
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        MacoPageHeader(title: "自动化", subtitle: "定时任务由后台服务执行，退出 Maco 后仍可继续。") {
                            MacoFlowLayout(spacing: 8) {
                            Button(L10n.tr("后台任务日志")) { showsLogs = true }
                            Button(L10n.tr(model.serviceStatus == .enabled ? "关闭后台服务" : "开启后台服务")) {
                                Task { await model.setServiceEnabled(model.serviceStatus != .enabled) }
                            }.disabled(model.busy)
                        }
                        }
                        Text(L10n.tr("定时任务由登录后台服务执行，退出 Maco 后继续；可在系统设置的登录项中关闭。任务只读取状态，不自动删除文件。"))
                            .font(.callout).foregroundStyle(.secondary)
                        if model.serviceStatus == .requiresApproval {
                            Button(L10n.tr("打开系统登录项设置")) { SMAppService.openSystemSettingsLoginItems() }
                        }
                        HStack {
                            MacoStatusBadge(title: statusTitle, color: model.serviceStatus == .enabled ? MacoPalette.success : MacoPalette.warning)
                            Spacer()
                            Button(L10n.tr("新增任务")) { addingJob = true }
                                .buttonStyle(MacoButtonStyle(prominent: true)).disabled(!model.canEdit)
                                .sheet(isPresented: $addingJob) {
                                    VStack(alignment: .leading, spacing: 16) {
                                        MacoSheetHeader(title: "新增定时任务", subtitle: "创建后默认关闭；立即运行与启用调度是两个独立动作。", symbol: "clock.badge.plus")
                                        ScrollView { creationForm }
                                        HStack {
                                            Button(L10n.tr("取消")) { addingJob = false }.keyboardShortcut(.cancelAction)
                                            Spacer()
                                            Button(L10n.tr("添加任务（默认关闭）")) { add() }
                                                .buttonStyle(MacoButtonStyle(prominent: true))
                                                .disabled(!model.canEdit || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (kind == .networkProbe && address.isEmpty))
                                        }.macoInspectorFooter()
                                        if let error = model.error { Text(L10n.tr(error)).font(.caption).foregroundStyle(MacoPalette.danger) }
                                    }.macoSheet().frame(width: 620, height: 520)
                                }
                        }
                        Picker(L10n.tr("自动化页面"), selection: $showingHistory) {
                            Text(L10n.tr("定时任务")).tag(false)
                            Text(L10n.tr("任务执行历史")).tag(true)
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 260)
                        if showingHistory {
                            executionHistory.frame(height: max(220, geometry.size.height - 450))
                            if let entry = model.state.results.first(where: { $0.id == selectedResult }) {
                                MacoNotice(text: entry.error ?? resultDescription(entry), color: entry.error == nil ? MacoPalette.success : MacoPalette.danger)
                            }
                        } else {
                        Table(model.state.jobs) {
                            TableColumn(L10n.tr("任务名称")) { job in
                                Toggle(job.name, isOn: Binding(get: { job.enabled }, set: { value in
                                    var jobs = model.state.jobs; if let index = jobs.firstIndex(where: { $0.id == job.id }) { jobs[index].enabled = value }
                                    Task { await model.save(jobs) }
                                })).disabled(!model.canEdit)
                            }
                            TableColumn(L10n.tr("启用状态")) { job in
                                Text(L10n.tr(job.enabled ? "已启用" : "未启用")).foregroundStyle(job.enabled ? Color.green : Color.secondary)
                            }.width(75)
                            TableColumn(L10n.tr("任务类型")) { Text(title($0.kind)) }
                            TableColumn(L10n.tr("时间间隔")) { Text(L10n.format("每 %d 分钟", Int($0.interval / 60))) }
                            TableColumn(L10n.tr("下次执行")) { job in
                                if let next = model.state.nextRuns[job.id.uuidString], job.enabled { Text(next, style: .time) } else { Text(L10n.tr("未启用")) }
                            }
                            TableColumn(L10n.tr("上次执行时间")) { job in
                                if let result = model.state.results.first(where: { $0.taskID == job.id }) {
                                    Text(L10n.date(result.finished)).font(.caption).help(L10n.date(result.finished))
                                } else { Text(L10n.tr("尚未执行")) }
                            }
                            TableColumn(L10n.tr("执行方式")) { job in
                                if let result = model.state.results.first(where: { $0.taskID == job.id }) {
                                    Text(L10n.tr(result.trigger == .manual ? "手动运行" : (result.trigger == .scheduled ? "定时运行" : "历史记录")))
                                } else { Text("—") }
                            }.width(85)
                            TableColumn(L10n.tr("最近结果")) { job in Text(result(job)) }
                            TableColumn(L10n.tr("操作")) { job in
                                HStack {
                                    Button(L10n.tr("立即运行")) { Task { await model.run(job) } }
                                    Button(role: .destructive) { Task { await model.save(model.state.jobs.filter { $0.id != job.id }) } } label: { Image(systemName: "minus.circle") }.help(L10n.tr("删除任务"))
                                }.disabled(!model.canEdit || model.state.runningTaskIDs?.contains(job.id) == true)
                            }.width(145)
                        }.macoTable().frame(height: max(220, geometry.size.height - 350))
                        }
                        Text(L10n.tr("任务需要勾选启用才会定时执行；新任务默认关闭。“立即运行”不改变启用状态。")) .font(.caption).foregroundStyle(.secondary)
                        if let error = model.error { Text(L10n.tr(error)).foregroundStyle(.red).textSelection(.enabled) }
                        Text(L10n.tr("休眠或重启后，错过的任务只补执行一次；最多同时运行两个任务。" )).font(.caption).foregroundStyle(.secondary)
                    }.padding(24)
                }
            }.task { await model.observe() }
            .sheet(isPresented: $showsLogs) {
                VStack {
                    if let url = BackgroundSharedLocation.directory?.appendingPathComponent("Logs/migration.log") {
                        OperationLogView(model: OperationLogViewModel(url: url))
                    }
                    Button(L10n.tr("完成")) { showsLogs = false }.keyboardShortcut(.defaultAction)
                }.frame(minWidth: 900, minHeight: 500).padding()
            }
        }
    }
    private var executionHistory: some View {
        Table(model.state.results.sorted { $0.finished > $1.finished }, selection: $selectedResult) {
            TableColumn(L10n.tr("任务名称")) { entry in
                Text(model.state.jobs.first(where: { $0.id == entry.taskID })?.name ?? L10n.tr("已删除的任务"))
            }.width(min: 130, ideal: 200)
            TableColumn(L10n.tr("执行方式")) { entry in
                MacoStatusBadge(title: L10n.tr(entry.trigger == .manual ? "手动运行" : entry.trigger == .scheduled ? "定时运行" : "历史记录"), color: MacoPalette.accent)
            }.width(100)
            TableColumn(L10n.tr("开始时间")) { Text(L10n.date($0.started)).font(.caption) }.width(min: 130, ideal: 160)
            TableColumn(L10n.tr("耗时")) { Text(String(format: "%.1f s", max(0, $0.finished.timeIntervalSince($0.started)))).monospacedDigit() }.width(75)
            TableColumn(L10n.tr("执行结果")) { entry in
                Text(entry.error ?? resultDescription(entry)).foregroundStyle(entry.error == nil ? MacoPalette.secondary : MacoPalette.danger)
                    .lineLimit(1).help(entry.error ?? resultDescription(entry))
            }
        }.macoTable().overlay { if model.state.results.isEmpty { MacoEmptyState(title: "尚未执行", detail: "手动运行与定时运行的结果将在这里分别记录。", symbol: "clock.arrow.circlepath") } }
    }
    private func resultDescription(_ entry: BackgroundTaskResult) -> String {
        if let date = entry.aiUsageUpdatedAt { return L10n.format("额度已更新 · %@", L10n.date(date, dateStyle: .abbreviated, timeStyle: .shortened)) }
        if let probe = entry.network { return L10n.tr(probe.online ? "在线" : "离线") }
        if let available = entry.snapshot?.diskAvailable { return ByteCountFormatter.string(fromByteCount: available, countStyle: .file) }
        return L10n.tr("完成")
    }
    private var creationForm: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 18) {
                MacoInspectorRow(title: "任务名称") { TextField(L10n.tr("任务名称"), text: $name).textFieldStyle(.roundedBorder) }
                MacoInspectorRow(title: "任务类型") {
                    Picker(L10n.tr("任务类型"), selection: $kind) {
                        ForEach(ScheduledBackgroundTask.Kind.allCases, id: \.self) { Text(title($0)).tag($0) }
                    }.labelsHidden().frame(width: 210)
                }
                MacoInspectorRow(title: "执行间隔") {
                    Stepper(value: $minutes, in: 1...1440) { Text(L10n.format("每 %d 分钟", minutes)).monospacedDigit() }.frame(width: 200)
                }
                if kind == .networkProbe {
                    MacoInspectorRow(title: "探测类型") {
                        Picker(L10n.tr("探测类型"), selection: $networkKind) {
                            ForEach(BackgroundNetworkRequest.Kind.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
                        }.labelsHidden().frame(width: 160)
                    }
                    MacoInspectorRow(title: "地址") { TextField(L10n.tr("主机、网址或 host:port"), text: $address).textFieldStyle(.roundedBorder) }
                }
            }.macoCard()
            MacoStatusBadge(title: L10n.tr("新任务默认关闭"), color: MacoPalette.warning)
            if kind == .chatGPTUsage || kind == .openAIAPIBalance || kind == .deepSeekBalance {
                MacoNotice(text: "额度任务退出 Maco 后仍会执行；请先在概览的额度卡片设置凭据。失败保留缓存，不调用模型或自动充值。")
            }
        }
    }
    private var statusTitle: String {
        switch model.serviceStatus {
        case .enabled: return L10n.tr("后台服务已开启")
        case .requiresApproval: return L10n.tr("等待系统批准")
        case .notFound:
            let component = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchAgents/com.chenbitao.maco.background-agent.plist")
            return L10n.tr(FileManager.default.fileExists(atPath: component.path) ? "后台服务未开启" : "后台服务组件未找到")
        default: return L10n.tr("后台服务未开启")
        }
    }
    private func title(_ kind: ScheduledBackgroundTask.Kind) -> String {
        switch kind {
        case .systemSnapshot: return L10n.tr("系统状态快照")
        case .diskSpace: return L10n.tr("磁盘空间检查")
        case .networkProbe: return L10n.tr("网络探测")
        case .chatGPTUsage: return L10n.tr("ChatGPT 订阅额度")
        case .openAIAPIBalance: return L10n.tr("OpenAI API 额度")
        case .deepSeekBalance: return L10n.tr("DeepSeek 余额")
        }
    }
    private func result(_ job: ScheduledBackgroundTask) -> String {
        if model.state.runningTaskIDs?.contains(job.id) == true { return L10n.tr("执行中") }
        guard let value = model.state.results.first(where: { $0.taskID == job.id }) else { return L10n.tr("尚未执行") }
        if let error = value.error { return L10n.tr(error) }
        if value.aiUsageKind != nil, let updated = value.aiUsageUpdatedAt { return L10n.format("额度已更新 · %@", L10n.date(updated, dateStyle: .abbreviated, timeStyle: .shortened)) }
        if let probe = value.network { return L10n.tr(probe.online ? "在线" : "离线") }
        if job.kind == .systemSnapshot, let snapshot = value.snapshot { return L10n.format("系统负载 %.2f", snapshot.loadAverage) }
        if let available = value.snapshot?.diskAvailable { return ByteCountFormatter.string(fromByteCount: available, countStyle: .file) }
        return L10n.tr("完成")
    }
    private func add() {
        let job = ScheduledBackgroundTask(name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind, interval: Double(minutes * 60),
            network: kind == .networkProbe ? .init(kind: networkKind, address: address.trimmingCharacters(in: .whitespacesAndNewlines)) : nil)
        Task { await model.save(model.state.jobs + [job]); if model.error == nil { name = ""; address = ""; addingJob = false } }
    }
}
