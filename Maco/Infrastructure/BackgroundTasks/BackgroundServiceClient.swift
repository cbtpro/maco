import Foundation
import ServiceManagement

struct BackgroundServiceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private final class BackgroundReply<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    init(_ value: CheckedContinuation<Value, Error>) { continuation = value }
    func finish(_ result: Result<Value, Error>) {
        lock.lock(); let current = continuation; continuation = nil; lock.unlock()
        current?.resume(with: result)
    }
}

enum BackgroundServiceClient {
    static func call<Value>(_ connection: NSXPCConnection, interface: Protocol, directoryGrants: Bool = false,
                            _ invoke: @escaping (Any, @escaping (Value) -> Void) -> Void) async throws -> Value {
        defer { connection.invalidate() }
        connection.remoteObjectInterface = NSXPCInterface(with: interface)
        connection.resume()
        if directoryGrants { try await SandboxDirectoryGrantClient.authorize(connection) }
        return try await withCheckedThrowingContinuation { continuation in
            let once = BackgroundReply(continuation)
            connection.interruptionHandler = { once.finish(.failure(BackgroundServiceError(message: "后台服务连接中断。"))) }
            connection.invalidationHandler = { once.finish(.failure(BackgroundServiceError(message: "后台服务未连接，请检查服务状态。"))) }
            let proxy = connection.remoteObjectProxyWithErrorHandler { once.finish(.failure($0)) }
            invoke(proxy) { once.finish(.success($0)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
                once.finish(.failure(BackgroundServiceError(message: "后台辅助进程响应超时。")))
            }
        }
    }
    static func helper<Value>(_ invoke: @escaping (MacoHelperXPC, @escaping (Value) -> Void) -> Void) async throws -> Value {
        guard let identifier = Bundle.main.bundleIdentifier else { throw BackgroundTaskError.invalidConfiguration }
        return try await call(NSXPCConnection(serviceName: identifier + ".migration-helper"), interface: MacoHelperXPC.self, directoryGrants: true) { proxy, finish in
            guard let proxy = proxy as? MacoHelperXPC else { return }
            invoke(proxy, finish)
        }
    }
    static func agent<Value>(_ invoke: @escaping (BackgroundAgentXPC, @escaping (Value) -> Void) -> Void) async throws -> Value {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "MacoBackgroundGroupIdentifier") as? String else { throw BackgroundTaskError.invalidConfiguration }
        guard let parent = Bundle.main.bundleIdentifier,
              let team = Bundle.main.object(forInfoDictionaryKey: "MacoDevelopmentTeam") as? String,
              let requirement = BackgroundClientIdentity.requirement(identifier: parent + ".background-agent", team: team) else { throw BackgroundTaskError.invalidConfiguration }
        let connection = NSXPCConnection(machServiceName: group + ".background-agent", options: [])
        connection.setCodeSigningRequirement(requirement)
        return try await call(connection, interface: BackgroundAgentXPC.self) { proxy, finish in
            guard let proxy = proxy as? BackgroundAgentXPC else { return }
            invoke(proxy, finish)
        }
    }
    static func decode<Value: Decodable>(_ response: (Data?, String?), as: Value.Type) throws -> Value {
        if let error = response.1 { throw BackgroundServiceError(message: error) }
        guard let data = response.0, data.count <= 256 * 1024 else { throw BackgroundTaskError.invalidConfiguration }
        return try JSONDecoder().decode(Value.self, from: data)
    }
}

enum BackgroundProbeClient {
    static func probe(_ request: BackgroundNetworkRequest) async -> BackgroundNetworkResult {
        do {
            #if MACO_TEST_HOST
            return try await NetworkProbeExecutor.probe(request)
            #else
            try request.validate()
            let data = try JSONEncoder().encode(request)
            let response: (Data?, String?) = try await BackgroundServiceClient.helper { proxy, finish in
                proxy.probeNetwork(data) { finish(($0, $1)) }
            }
            return try BackgroundServiceClient.decode(response, as: BackgroundNetworkResult.self)
            #endif
        } catch { return .init(online: false, latency: nil, error: error.localizedDescription) }
    }
}
protocol BackgroundMetricsProviding {
    func fetch() async throws -> BackgroundSystemSnapshot
}
struct BackgroundMetricsClient: BackgroundMetricsProviding {
    func fetch() async throws -> BackgroundSystemSnapshot {
        #if MACO_TEST_HOST
        throw BackgroundServiceError(message: "测试宿主不能控制真实应用。")
        #else
        let agentEnabled = await MainActor.run { SMAppService.agent(plistName: "com.chenbitao.maco.background-agent.plist").status == .enabled }
        let response: (Data?, String?)
        if agentEnabled {
            response = try await BackgroundServiceClient.agent { proxy, finish in proxy.systemSnapshot { finish(($0, $1)) } }
        } else {
            response = try await BackgroundServiceClient.helper { proxy, finish in proxy.systemSnapshot { finish(($0, $1)) } }
        }
        return try BackgroundServiceClient.decode(response, as: BackgroundSystemSnapshot.self)
        #endif
    }
}
