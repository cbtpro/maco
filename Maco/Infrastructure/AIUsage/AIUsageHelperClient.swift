import Foundation

private final class AIUsageReply<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    init(_ continuation: CheckedContinuation<Value, Error>) { self.continuation = continuation }
    func finish(_ result: Result<Value, Error>) {
        lock.lock(); let current = continuation; continuation = nil; lock.unlock()
        current?.resume(with: result)
    }
}

enum AIUsageHelperClient {
    static func call<Value>(_ invoke: @escaping (MacoAIUsageXPC, @escaping (Value) -> Void) -> Void) async throws -> Value {
        try await exchange(interface: MacoAIUsageXPC.self) { proxy, finish in
            guard let proxy = proxy as? MacoAIUsageXPC else { return }
            invoke(proxy, finish)
        }
    }
    static func read<Value>(_ invoke: @escaping (MacoAIUsageReadingXPC, @escaping (Value) -> Void) -> Void) async throws -> Value {
        try await exchange(interface: MacoAIUsageReadingXPC.self) { proxy, finish in
            guard let proxy = proxy as? MacoAIUsageReadingXPC else { return }
            invoke(proxy, finish)
        }
    }
    private static func exchange<Value>(interface: Protocol, _ invoke: @escaping (Any, @escaping (Value) -> Void) -> Void) async throws -> Value {
        #if MACO_TEST_HOST
        throw AIUsageError.cliUnavailable
        #else
        guard ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1",
              let parent = Bundle.main.object(forInfoDictionaryKey: "MacoParentBundleIdentifier") as? String ?? Bundle.main.bundleIdentifier else { throw AIUsageError.cliUnavailable }
        let connection = NSXPCConnection(serviceName: parent + ".background-agent.ai-usage-helper")
        defer { connection.invalidate() }
        connection.remoteObjectInterface = NSXPCInterface(with: interface)
        connection.resume()
        try await SandboxDirectoryGrantClient.authorize(connection)
        return try await withCheckedThrowingContinuation { continuation in
            let once = AIUsageReply(continuation)
            connection.interruptionHandler = { once.finish(.failure(AIUsageError.cliUnavailable)) }
            connection.invalidationHandler = { once.finish(.failure(AIUsageError.cliUnavailable)) }
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in once.finish(.failure(AIUsageError.cliUnavailable)) }
            invoke(proxy) { once.finish(.success($0)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { once.finish(.failure(AIUsageError.timeout)) }
        }
        #endif
    }
    static func refresh(_ kind: AIUsageKind) async throws -> AIUsageRecord {
        let response: (Data?, String?) = try await read { proxy, finish in proxy.refreshAIUsage(kind.rawValue) { finish(($0, $1)) } }
        if let error = response.1 { throw AIUsageError(rawValue: error) ?? .network }
        guard let data = response.0, data.count <= 256 * 1024,
              let value = try? JSONDecoder().decode(AIUsageRecord.self, from: data), value.kind == kind else { throw AIUsageError.invalidData }
        return value
    }
}
