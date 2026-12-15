import Foundation

/// Both XPC and HTTP enter the same scheduler actor; HTTP never rewrites schedule files.
struct BackgroundManagementService: WebManagementProviding {
    let scheduler: BackgroundScheduler
    let bridge: WebNativeBridge
    let directory: URL
    func read(_ resource: String) async throws -> Data {
        switch resource {
        case "system": return try WebJSON.encode(SystemMetricsSampler.sample())
        case "automations": return try await scheduler.webSnapshot()
        case "usage": return try WebJSON.encode(AIUsageCache().loadRecords().values.sorted { $0.kind.rawValue < $1.kind.rawValue })
        case "logs":
            let entries = try OperationLogReader(url: directory.appendingPathComponent("Logs/migration.log"), maximumBytesPerFile: 64 * 1024, maximumEntries: 100).read()
            struct Entry: Encodable { let timestamp: Date?; let event: String; let level: String }
            return try WebJSON.encode(entries.entries.map { Entry(timestamp: $0.timestamp, event: $0.event, level: $0.level.rawValue) })
        default: throw WebManagementFailure.invalid
        }
    }
    func editAutomation(_ id: UUID?, edit: WebAutomationEdit?) async throws -> Data { try await scheduler.webEdit(id, edit: edit) }
    func runAutomation(_ id: UUID) async throws -> Data { try await scheduler.run(id); return try await scheduler.webSnapshot() }
    func fileOperation(_ command: WebFileCommand) async throws -> Data { try await bridge.perform(command) }
    func containerOperation(_ request: ContainerRequest) async throws -> ContainerResponse {
        do { return try await ContainerHelperClient().request(request) }
        catch { throw WebManagementFailure(status: 409, message: error.localizedDescription) }
    }
}

actor WebNativeBridge {
    private var endpoint: NSXPCListenerEndpoint?
    func register(_ value: NSXPCListenerEndpoint) { endpoint = value }
    func perform(_ command: WebFileCommand) async throws -> Data {
        guard let endpoint,
              let parent = Bundle.main.object(forInfoDictionaryKey: "MacoParentBundleIdentifier") as? String,
              let team = Bundle.main.object(forInfoDictionaryKey: "MacoDevelopmentTeam") as? String,
              let requirement = BackgroundClientIdentity.requirement(identifier: parent, team: team) else {
            throw WebManagementFailure(status: 503, message: "请先打开 Maco。文件操作使用原生迁移引擎和已保存的目录授权。")
        }
        let connection = NSXPCConnection(listenerEndpoint: endpoint)
        connection.setCodeSigningRequirement(requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: WebNativeOperationsXPC.self)
        defer { connection.invalidate() }
        let data = try WebJSON.encode(command)
        return try await withCheckedThrowingContinuation { continuation in
            let once = WebBridgeReply(continuation)
            connection.invalidationHandler = { once.finish(.failure(WebManagementFailure(status: 503, message: "Maco 文件操作连接已断开，请打开 Maco 后重试。"))) }
            connection.interruptionHandler = connection.invalidationHandler
            connection.resume()
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in once.finish(.failure(WebManagementFailure(status: 503, message: "Maco 原生文件服务不可用。"))) }) as? WebNativeOperationsXPC else { return }
            proxy.performWebFileOperation(data) { data, error in
                if let error { once.finish(.failure(WebManagementFailure(status: 409, message: error))) }
                else if let data, data.count <= 1024 * 1024 { once.finish(.success(data)) }
                else { once.finish(.failure(WebManagementFailure.invalid)) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { once.finish(.failure(WebManagementFailure(status: 503, message: "Maco 文件服务响应超时，请先查询任务状态。"))) }
        }
    }
}
private final class WebBridgeReply: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    init(_ continuation: CheckedContinuation<Data, Error>) { self.continuation = continuation }
    func finish(_ result: Result<Data, Error>) {
        lock.lock(); let current = continuation; continuation = nil; lock.unlock()
        current?.resume(with: result)
    }
}
