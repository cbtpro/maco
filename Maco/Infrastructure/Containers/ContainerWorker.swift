import Foundation
#if MACO_CONTAINER_HELPER
import XPC
#endif

actor ContainerWorker: ContainerProviding {
    let adapter: ContainerEngineAdapting
    let store: ContainerJobStore
    let log: OperationLog
    private var requestsInFlight = 0
    private var cache: [String: (Date, Bool, ContainerSnapshot)] = [:]
    init(adapter: ContainerEngineAdapting = DockerContainerAdapter(), store: ContainerJobStore, log: OperationLog) {
        self.adapter = adapter; self.store = store; self.log = log
    }
    func request(_ request: ContainerRequest) async throws -> ContainerResponse {
        if request.action == .jobs { return .init(jobs: try store.recoverInterrupted()) }
        guard requestsInFlight < 2 else { throw ContainerFailure("容器服务正在处理其他请求，请稍后刷新。") }
        requestsInFlight += 1; defer { requestsInFlight -= 1 }
        cache = cache.filter { Date().timeIntervalSince($0.value.0) < 30 }
        let environments = try await adapter.environments()
        if request.action == .environments { return .init(environments: environments) }
        guard let environment = environments.first(where: { $0.id == request.environmentID }), environment.isLocal else { throw ContainerFailure("连接不存在、已变化或不是本地连接，请重新识别环境。") }
        switch request.action {
        case .snapshot:
            let metrics = request.includeMetrics != false
            if let value = cache[environment.id], Date().timeIntervalSince(value.0) < 3, !metrics || value.1 { return .init(snapshot: value.2) }
            let snapshot = try await adapter.snapshot(environment, metrics: metrics)
            cache[environment.id] = (Date(), metrics, snapshot); return .init(snapshot: snapshot)
        case .logs:
            guard let id = request.containerID, ContainerDecoding.validID(id) else { throw ContainerFailure("请先选择容器。") }
            return .init(log: try await adapter.logs(environment, id: id))
        case .space: return .init(space: try await adapter.space(environment))
        case .cleanupPreview: return .init(preview: try await adapter.cleanupPreview(environment))
        case .lifecycle: return try await accept(request, environment: environment)
        case .environments, .jobs: throw ContainerFailure("请求无效。")
        }
    }
    private func accept(_ request: ContainerRequest, environment: ContainerEnvironment) async throws -> ContainerResponse {
        guard request.confirmed == true, let action = request.lifecycle, let operationID = request.operationID,
              let owner = request.owner, !owner.isEmpty, owner.utf8.count <= 120 else { throw ContainerFailure("请确认具体容器、连接和操作后再执行。") }
        let supplied = request.containerIDs ?? []
        guard !supplied.isEmpty, supplied.count <= 50,
              supplied.allSatisfy(ContainerDecoding.validID), Set(supplied).count == supplied.count else { throw ContainerFailure("请选择最多 50 个容器，项目和容器选择不能同时提交。") }
        if let prior = try store.load().first(where: { $0.id == operationID }) {
            guard prior.environmentID == environment.id, prior.action == action.rawValue, prior.owner == owner,
                  prior.project == request.project, Set(prior.containerIDs) == Set(supplied) else { throw ContainerFailure("操作编号已被其他请求使用。") }
            return .init(jobs: [prior])
        }
        let lease = try ContainerJobLease(directory: store.directory)
        let current = try await adapter.snapshot(environment, metrics: false)
        guard request.project == nil || !current.truncated else { throw ContainerFailure("容器数量超过项目操作上限，请使用容器工具执行完整项目操作。") }
        let ids: [String]
        if let project = request.project {
            let members = current.containers.filter { $0.project == project }.map(\.id)
            guard Set(members) == Set(supplied) else { throw ContainerFailure("项目成员已变化，请刷新并重新确认整个项目。") }
            ids = members
        } else { ids = supplied }
        guard !ids.isEmpty, ids.count <= 50, ids.allSatisfy({ id in current.containers.contains { $0.id == id } }) else { throw ContainerFailure("项目或容器已变化，请刷新后重新选择。") }
        var jobs = try store.load()
        for index in jobs.indices where ["queued", "running"].contains(jobs[index].state) { jobs[index].state = "interrupted"; jobs[index].finishedAt = Date() }
        let job = ContainerJob(id: operationID, environmentID: environment.id, action: action.rawValue, containerIDs: ids, owner: owner, project: request.project, createdAt: Date(), state: "queued")
        jobs.insert(job, at: 0); try store.save(jobs)
        log.write("containers.job_accepted", fields: ["jobID": job.id.uuidString, "environmentID": environment.id, "action": action.rawValue, "count": ids.count, "owner": owner])
        Task { await self.execute(job, environment: environment, action: action, lease: lease) }
        return .init(jobs: [job])
    }
    private func execute(_ job: ContainerJob, environment: ContainerEnvironment, action: ContainerRequest.Lifecycle, lease: ContainerJobLease) async {
        #if MACO_CONTAINER_HELPER
        xpc_transaction_begin()
        defer { xpc_transaction_end() }
        #endif
        defer { withExtendedLifetime(lease) {} }
        var value = job; value.state = "running"
        do {
            let directoryLease = try SandboxDirectoryGrants.acquire()
            defer { withExtendedLifetime(directoryLease) {} }
            try persist(value)
            for id in job.containerIDs {
                do {
                    // Re-resolve on every item: a changed endpoint is never treated as the reviewed engine.
                    guard try await adapter.environments().contains(where: { $0.id == environment.id && $0.isLocal }) else { throw ContainerFailure("连接已变化，后续操作已停止。") }
                    try await adapter.lifecycle(environment, action: action, id: id)
                    value.results.append(.init(containerID: id, succeeded: true, message: "操作完成"))
                } catch { value.results.append(.init(containerID: id, succeeded: false, message: String(error.localizedDescription.prefix(512)))) }
                value.completed += 1; cache.removeValue(forKey: environment.id)
                try persist(value)
            }
            value.state = value.results.allSatisfy(\.succeeded) ? "completed" : "failed"; value.finishedAt = Date(); try persist(value)
            log.write("containers.job_finished", fields: ["jobID": value.id.uuidString, "state": value.state, "count": value.completed])
        } catch {
            // Durable queued/running state is recovered as interrupted; it is never automatically replayed.
            log.write("containers.job_storage_failed", fields: ["jobID": value.id.uuidString])
        }
    }
    private func persist(_ job: ContainerJob) throws {
        var values = try store.load(); values.removeAll { $0.id == job.id }; values.insert(job, at: 0); try store.save(values)
    }
}
