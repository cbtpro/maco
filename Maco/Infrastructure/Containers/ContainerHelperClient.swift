import Foundation

struct ContainerHelperClient: ContainerProviding {
    func request(_ request: ContainerRequest) async throws -> ContainerResponse {
        #if MACO_TEST_HOST
        throw ContainerFailure("测试宿主不能操作真实容器。")
        #else
        guard ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1",
              let parent = Bundle.main.object(forInfoDictionaryKey: "MacoParentBundleIdentifier") as? String ?? Bundle.main.bundleIdentifier,
              let team = Bundle.main.object(forInfoDictionaryKey: "MacoDevelopmentTeam") as? String,
              let requirement = BackgroundClientIdentity.requirement(identifier: parent + ".background-agent.container-helper", team: team) else { throw ContainerFailure("容器辅助程序配置不可用。") }
        let connection = NSXPCConnection(serviceName: parent + ".background-agent.container-helper")
        connection.setCodeSigningRequirement(requirement)
        defer { connection.invalidate() }
        let data = try ContainerWire.encode(request)
        guard data.count <= 8192 else { throw ContainerFailure("容器请求超过上限。") }
        connection.remoteObjectInterface = NSXPCInterface(with: MacoContainerXPC.self)
        connection.resume()
        try await SandboxDirectoryGrantClient.authorize(connection)
        let reply: Data = try await withCheckedThrowingContinuation { continuation in
            let once = ContainerReply(continuation)
            connection.invalidationHandler = { once.finish(.failure(ContainerFailure("容器辅助程序连接已断开，请重试。"))) }
            connection.interruptionHandler = connection.invalidationHandler
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in once.finish(.failure(ContainerFailure("容器辅助程序不可用。"))) }) as? MacoContainerXPC else { return }
            proxy.containerRequest(data) { data, error in
                if let error { once.finish(.failure(ContainerFailure(error))) }
                else if let data, data.count <= 1024 * 1024 { once.finish(.success(data)) }
                else { once.finish(.failure(ContainerFailure("容器返回数据超过上限或无效。"))) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 25) { once.finish(.failure(ContainerFailure("容器服务响应超时，请先查看任务状态，避免重复操作。"))) }
        }
        return try ContainerWire.decode(ContainerResponse.self, reply)
        #endif
    }
}
private final class ContainerReply: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    init(_ continuation: CheckedContinuation<Data, Error>) { self.continuation = continuation }
    func finish(_ result: Result<Data, Error>) { lock.lock(); let current = continuation; continuation = nil; lock.unlock(); current?.resume(with: result) }
}
