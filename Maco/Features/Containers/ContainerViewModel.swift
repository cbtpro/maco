import AppKit
import Combine
import Foundation

struct ContainerActionProposal: Identifiable {
    var id = UUID()
    var environmentID: String
    var environmentName: String
    var action: ContainerRequest.Lifecycle
    var ids: [String]
    var names: [String]
    var project: String?
    var createdAt = Date()
}
struct ContainerProjectRow: Identifiable {
    var id: String
    var count: Int
    var running: Int
    var issues: Int
    var cpu: Double
    var memory: Int64
}
@MainActor
final class ContainerViewModel: ObservableObject {
    @Published private(set) var environments: [ContainerEnvironment] = []
    @Published var environmentID = "" { didSet { if oldValue != environmentID { generation += 1; snapshot = nil; log = nil; space = nil; preview = nil; selection = []; error = nil; connectionState = .unknown; connectionCheckedAt = nil } } }
    @Published private(set) var connectionState: ContainerConnectionState = .unknown
    @Published private(set) var connectionCheckedAt: Date?
    @Published private(set) var snapshot: ContainerSnapshot?
    @Published private(set) var log: ContainerLog?
    @Published private(set) var space: ContainerSpaceReport?
    @Published private(set) var preview: ContainerCleanupPreview?
    @Published private(set) var jobs: [ContainerJob] = []
    @Published private(set) var busy = false
    @Published private(set) var logBusy = false
    @Published private(set) var spaceBusy = false
    @Published var error: String?
    @Published var query = ""
    @Published var logQuery = ""
    @Published var onlyIssues = false
    @Published var autoRefresh = true
    @Published var selection = Set<String>() { didSet { if oldValue != selection { log = nil; logQuery = "" } } }
    @Published var pending: ContainerActionProposal?
    @Published var detailTab = "info"
    @Published var page = "containers"
    private let service: ContainerProviding
    private var generation = 0
    init(service: ContainerProviding = ContainerHelperClient()) { self.service = service }
    var environment: ContainerEnvironment? { environments.first { $0.id == environmentID } }
    var rows: [ContainerInstance] {
        (snapshot?.containers ?? []).filter { row in
            (!onlyIssues || !row.issues.isEmpty) && (query.isEmpty || [row.name,row.project,row.service,row.image,row.ports,row.id].contains { $0.localizedStandardContains(query) })
        }
    }
    var focused: ContainerInstance? { snapshot?.containers.first { selection.contains($0.id) } }
    var selected: [ContainerInstance] { rows.filter { selection.contains($0.id) } }
    var projects: [ContainerProjectRow] {
        Dictionary(grouping: (snapshot?.containers ?? []).filter { !$0.project.isEmpty && Set(rows.map(\.project)).contains($0.project) }, by: \.project).map { name, values in
            let metrics = (snapshot?.metrics ?? []).filter { sample in values.contains { $0.id == sample.id } }
            return .init(id: name, count: values.count, running: values.filter { $0.state == "running" }.count, issues: values.filter { !$0.issues.isEmpty }.count,
                cpu: metrics.compactMap(\.cpuPercent).reduce(0,+), memory: metrics.compactMap(\.memoryBytes).reduce(0,+))
        }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }
    var visibleLog: String {
        guard let log else { return "" }
        if logQuery.isEmpty { return log.text }
        return log.text.components(separatedBy: .newlines).filter { $0.localizedStandardContains(logQuery) }.joined(separator: "\n")
    }
    var canAct: Bool { connectionState == .ready && snapshot != nil && environment?.isLocal == true && !busy && !jobs.contains { ["queued","running"].contains($0.state) } }
    func metric(_ id: String) -> ContainerMetric? { snapshot?.metrics.first { $0.id == id } }
    func discover() async {
        guard !busy else { return }; busy = true; defer { busy = false }
        connectionState = .checking
        do {
            let values = try await service.request(.init(action: .environments)).environments ?? []
            environments = values
            if !values.contains(where: { $0.id == environmentID }) { environmentID = values.first(where: { $0.isCurrent && $0.isLocal })?.id ?? values.first(where: \.isLocal)?.id ?? values.first?.id ?? "" }
            connectionState = environment.map { $0.isLocal ? .checking : .remoteOnly } ?? .clientMissing
            connectionCheckedAt = Date()
            error = values.isEmpty ? L10n.tr("未识别到容器连接。请安装或打开 Docker Desktop / OrbStack。") : nil
        } catch { environments = []; environmentID = ""; self.error = error.localizedDescription; connectionState = .classify(error.localizedDescription); connectionCheckedAt = Date() }
    }
    func refresh(detectConnection: Bool = false) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        var jobsFailure: String?
        do { jobs = try await service.request(.init(action: .jobs)).jobs ?? [] } catch { jobsFailure = error.localizedDescription; self.error = jobsFailure }
        if page == "jobs" && !detectConnection { error = jobsFailure; return }
        if page == "space" && !detectConnection { return }
        guard !spaceBusy, let environment, environment.isLocal else { return }
        let stamp = generation
        do {
            let response = try await service.request(.init(action: .snapshot, environmentID: environment.id))
            guard stamp == generation else { return }
            snapshot = response.snapshot; connectionState = snapshot == nil ? .unavailable : .ready; connectionCheckedAt = Date(); selection.formIntersection(Set(rows.map(\.id))); error = jobsFailure
            if detailTab == "logs", focused != nil { await loadLogs() }
        } catch { if stamp == generation { self.error = error.localizedDescription; connectionState = .classify(error.localizedDescription); connectionCheckedAt = Date() } }
    }
    func loadLogs() async {
        guard !logBusy, let row = focused else { return }
        logBusy = true; defer { logBusy = false }
        let stamp = generation, id = row.id
        do {
            let result = try await service.request(.init(action: .logs, environmentID: environmentID, containerID: id))
            guard stamp == generation, focused?.id == id else { return }
            log = result.log
        } catch { if stamp == generation { self.error = error.localizedDescription } }
    }
    func inspectSpace(preview: Bool = false) async {
        guard !spaceBusy, environment?.isLocal == true else { return }; spaceBusy = true; defer { spaceBusy = false }
        let stamp = generation
        do {
            let result = try await service.request(.init(action: preview ? .cleanupPreview : .space, environmentID: environmentID))
            guard stamp == generation else { return }
            if preview { self.preview = result.preview } else { space = result.space }
            error = nil
        } catch { if stamp == generation { self.error = error.localizedDescription } }
    }
    func propose(_ action: ContainerRequest.Lifecycle, project: String? = nil) {
        guard canAct, let environment else { return }
        let values = project.map { name in (snapshot?.containers ?? []).filter { $0.project == name } } ?? selected
        guard !values.isEmpty, values.count <= 50 else { error = L10n.tr("请选择 1–50 个容器。"); return }
        pending = .init(environmentID: environment.id, environmentName: environment.kind + " · " + environment.name, action: action, ids: values.map(\.id), names: values.map(\.name), project: project)
    }
    func submit() async {
        guard let proposal = pending, proposal.environmentID == environmentID, Date().timeIntervalSince(proposal.createdAt) < 600, canAct else { pending = nil; error = L10n.tr("操作方案已失效，请刷新后重新选择。"); return }
        pending = nil; busy = true; defer { busy = false }
        do {
            let result = try await service.request(.init(action: .lifecycle, environmentID: proposal.environmentID, containerIDs: proposal.ids, project: proposal.project, lifecycle: proposal.action, operationID: proposal.id, confirmed: true, owner: "native"))
            jobs = result.jobs ?? []; page = "jobs"; error = nil
        } catch { self.error = error.localizedDescription }
    }
    func copyLogs() { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(visibleLog, forType: .string) }
    func exportLogs() {
        guard log != nil else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "container.log"; panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try visibleLog.write(to: url, atomically: true, encoding: .utf8) } catch { self.error = error.localizedDescription }
    }
    func openEngine() {
        let identifier = environment?.kind == "OrbStack" ? "dev.kdrag0n.OrbStack" : "com.docker.docker"
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
    }
    func authorizeConfigurationDirectory() async {
        do {
            let authorized = try DirectoryPermissionPicker.authorize(UserDirectories.home.appendingPathComponent(".docker", isDirectory: true),
                message: "允许读取 Docker 配置以识别本机连接。此授权不修改配置、不启动引擎，也不会解除系统对套接字连接的限制。", prompt: "授权容器配置目录")
            if authorized { await discover(); await refresh(detectConnection: true) }
        } catch { self.error = error.localizedDescription }
    }
    func observe() async {
        await discover()
        await refresh(detectConnection: true)
        while !Task.isCancelled {
            if autoRefresh { await refresh() }
            do { try await Task.sleep(nanoseconds: page == "jobs" ? 2_000_000_000 : 5_000_000_000) } catch { return }
        }
    }
}
