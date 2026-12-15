import Foundation
import Network

/// Bounded, HTTP/1.1-only transport. Business operations live in WebManagementProviding.
final class WebHTTPServer: @unchecked Sendable {
    static let port: UInt16 = 17863
    typealias Handler = (WebHTTPRequest) async -> WebHTTPResponse
    private let queue = DispatchQueue(label: "com.chenbitao.maco.web", qos: .utility)
    private var listener: NWListener?
    private var clients: [UUID: WebHTTPClient] = [:]
    func start(allowLAN: Bool, handler: @escaping Handler, failed: @escaping () -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    let parameters = NWParameters.tcp
                    parameters.requiredLocalEndpoint = .hostPort(host: allowLAN ? .ipv4(.any) : .ipv4(.loopback), port: NWEndpoint.Port(rawValue: Self.port)!)
                    let listener = try NWListener(using: parameters)
                    self.listener = listener
                    var waiting = true
                    listener.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            if waiting { waiting = false; continuation.resume() }
                        case .failed, .cancelled:
                            if waiting { waiting = false; continuation.resume(throwing: WebManagementFailure(status: 503, message: "Web 服务无法监听，请检查端口 17863 是否被占用。")) }
                            else { failed() }
                        default: break
                        }
                    }
                    listener.newConnectionHandler = { connection in
                        guard case .hostPort(let host, _) = connection.endpoint,
                              WebManagementRouter.validHost(String(describing: host) + ":\(Self.port)", allowLAN: allowLAN) else { connection.cancel(); return }
                        guard self.clients.count < 16 else { connection.cancel(); return }
                        let id = UUID()
                        let client = WebHTTPClient(connection, peerAddress: String(describing: host), queue: self.queue, handler: handler) { self.clients.removeValue(forKey: id) }
                        self.clients[id] = client; client.start()
                    }
                    listener.start(queue: self.queue)
                    self.queue.asyncAfter(deadline: .now() + 5) {
                        if waiting { waiting = false; listener.cancel(); continuation.resume(throwing: WebManagementFailure(status: 503, message: "Web 服务启动超时。")) }
                    }
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
    func stop() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.listener?.stateUpdateHandler = nil; self.listener?.cancel(); self.listener = nil
                let clients = Array(self.clients.values); self.clients.removeAll()
                clients.forEach { $0.close() }; continuation.resume()
            }
        }
    }
}

private final class WebHTTPClient: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let peerAddress: String
    private let handler: WebHTTPServer.Handler
    private let finished: () -> Void
    private var buffer = Data()
    private var closed = false
    private var processing = false
    init(_ connection: NWConnection, peerAddress: String, queue: DispatchQueue, handler: @escaping WebHTTPServer.Handler, finished: @escaping () -> Void) {
        self.connection = connection; self.peerAddress = peerAddress; self.queue = queue; self.handler = handler; self.finished = finished
    }
    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.close() }
            if case .cancelled = state { self?.close() }
        }
        connection.start(queue: queue); receive()
        queue.asyncAfter(deadline: .now() + 20) { [weak self] in self?.close() }
    }
    private func receive() {
        guard !closed, !processing else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, complete, error in
            guard let self, !self.closed else { return }
            if let data { self.buffer.append(data) }
            do {
                guard self.buffer.count <= WebHTTPRequest.maximumHeader + WebHTTPRequest.maximumBody + 4 else { throw WebManagementFailure.invalid }
                if var request = try WebHTTPRequest.parse(self.buffer) {
                    request.peerAddress = self.peerAddress
                    self.processing = true; self.buffer.removeAll()
                    Task {
                        let response = await self.handler(request)
                        self.queue.async { self.send(response) }
                    }
                } else if complete || error != nil { self.close() }
                else { self.receive() }
            } catch { self.send(.error((error as? WebManagementFailure)?.status ?? 400, "请求格式无效。")) }
        }
    }
    private func send(_ response: WebHTTPResponse) {
        guard !closed else { return }
        connection.send(content: response.wire, completion: .contentProcessed { [weak self] _ in self?.close() })
    }
    func close() {
        guard !closed else { return }; closed = true
        connection.stateUpdateHandler = nil; connection.cancel(); finished()
    }
}
