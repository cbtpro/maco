import Darwin
import Foundation
import Network

enum NetworkProbeExecutor {
    static func probe(_ request: BackgroundNetworkRequest) async throws -> BackgroundNetworkResult {
        try request.validate()
        let result: (online: Bool, latency: Double?)
        switch request.kind {
        case .host:
            let value = await ping(address: request.address, count: 1, timeout: 3)
            result = (value != nil, value)
        case .http: result = await checkHTTP(address: request.address)
        case .dns: result = await checkDNS(address: request.address)
        case .tcp: result = await checkTCP(address: request.address)
        }
        return .init(online: result.online, latency: result.latency)
    }

    static func ping(address: String, count: Int, timeout: Int) async -> Double? {
        let host = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !host.hasPrefix("-"),
              host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        return await withCheckedContinuation { continuation in
            let completion = BackgroundPingCompletion(continuation)
            guard resolverSlots.wait(timeout: .now()) == .success else { completion.finish(nil); return }
            DispatchQueue.global(qos: .utility).async {
                defer { resolverSlots.signal() }
                completion.finish(ICMPProbe.ping(host: host, timeout: timeout))
            }
            // DNS resolution can outlive the socket timeout; never block the scheduler.
            DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(max(1, timeout) + 2)) {
                completion.finish(nil)
            }
        }
    }

    static func checkHTTP(address: String) async -> (online: Bool, latency: Double?) {
        let urlStr: String
        if address.hasPrefix("http://") || address.hasPrefix("https://") {
            urlStr = address
        } else {
            urlStr = "https://\(address)"
        }

        guard let components = URLComponents(string: urlStr),
              let host = components.host else {
            return (false, nil)
        }

        let isHTTPS = urlStr.hasPrefix("https://")
        let defaultPort = isHTTPS ? 443 : 80
        guard let port = UInt16(exactly: components.port ?? defaultPort), port > 0,
              let endpointPort = NWEndpoint.Port(rawValue: port) else {
            return (false, nil)
        }

        let connParams: NWParameters = isHTTPS ? .tls : .tcp
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: endpointPort)
        let connection = NWConnection(to: endpoint, using: connParams)

        let start = Date()

        return await withCheckedContinuation { continuation in
            let probe = BackgroundProbeState()
            let queue = DispatchQueue(label: "maco.http-probe.\(UUID().uuidString)")

            @Sendable func finish(_ online: Bool) {
                guard !probe.finished else { return }
                probe.finished = true
                connection.cancel()
                let latency = online ? Date().timeIntervalSince(start) * 1000 : nil
                continuation.resume(returning: (online, latency))
            }

            @Sendable func receiveResponse() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { content, _, complete, error in
                    guard !probe.finished else { return }
                    if let content { probe.response.append(content) }
                    if let response = String(data: probe.response, encoding: .utf8),
                       let end = response.range(of: "\r\n") {
                        let statusLine = response[..<end.lowerBound]
                        finish(statusLine.hasPrefix("HTTP/1.") || statusLine.hasPrefix("HTTP/2"))
                    } else if error != nil || complete || probe.response.count >= 8192 {
                        finish(false)
                    } else {
                        receiveResponse()
                    }
                }
            }

            connection.stateUpdateHandler = { (state: NWConnection.State) in
                switch state {
                case .ready:
                    let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
                    let query = components.percentEncodedQuery.map { "?\($0)" } ?? ""
                    let request = "HEAD \(path)\(query) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n\r\n"
                    let sendData = Data(request.utf8)
                    connection.send(content: sendData, completion: .idempotent)
                    receiveResponse()

                case .failed:
                    finish(false)

                default:
                    break
                }
            }

            connection.start(queue: queue)

            queue.asyncAfter(deadline: .now() + 10) {
                finish(false)
            }
        }
    }

    private static let resolverSlots = DispatchSemaphore(value: 4)
    static func checkDNS(address: String) async -> (online: Bool, latency: Double?) {
        let host = address.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return (false, nil) }
        let start = Date()
        return await withCheckedContinuation { continuation in
            let once = BackgroundNetworkCompletion(continuation)
            guard resolverSlots.wait(timeout: .now()) == .success else { once.finish((false, nil)); return }
            DispatchQueue.global(qos: .utility).async {
                defer { resolverSlots.signal() }
                var hints = addrinfo(); hints.ai_family = AF_UNSPEC; hints.ai_socktype = SOCK_STREAM
                var result: UnsafeMutablePointer<addrinfo>?
                let status = getaddrinfo(host, nil, &hints, &result)
                if let result { freeaddrinfo(result) }
                once.finish((status == 0, status == 0 ? Date().timeIntervalSince(start) * 1000 : nil))
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) { once.finish((false, nil)) }
        }
    }

    static func checkTCP(address: String) async -> (online: Bool, latency: Double?) {
        // Parse "host:port" format
        let parts = address.split(separator: ":")
        guard parts.count == 2, let port = UInt16(parts[1]), port > 0,
              let endpointPort = NWEndpoint.Port(rawValue: port) else {
            return (false, nil)
        }
        let host = String(parts[0])

        let endpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(host),
            port: endpointPort
        )
        let connection = NWConnection(to: endpoint, using: .tcp)

        let start = Date()

        return await withCheckedContinuation { continuation in
            let probe = BackgroundProbeState()
            let queue = DispatchQueue(label: "maco.tcp-probe.\(UUID().uuidString)")

            @Sendable func finish(_ online: Bool) {
                guard !probe.finished else { return }
                probe.finished = true
                connection.cancel()
                let latency = online ? Date().timeIntervalSince(start) * 1000 : nil
                continuation.resume(returning: (online, latency))
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(true)
                case .failed:
                    finish(false)
                default:
                    break
                }
            }

            connection.start(queue: queue)

            queue.asyncAfter(deadline: .now() + 10) {
                finish(false)
            }
        }
    }
}

private final class BackgroundProbeState: @unchecked Sendable {
    var finished = false
    var response = Data()
}
private final class BackgroundPingCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Double?, Never>?
    init(_ continuation: CheckedContinuation<Double?, Never>) { self.continuation = continuation }
    func finish(_ value: Double?) {
        lock.lock(); let current = continuation; continuation = nil; lock.unlock()
        current?.resume(returning: value)
    }
}

private final class BackgroundNetworkCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(online: Bool, latency: Double?), Never>?
    init(_ continuation: CheckedContinuation<(online: Bool, latency: Double?), Never>) { self.continuation = continuation }
    func finish(_ value: (online: Bool, latency: Double?)) {
        lock.lock(); let current = continuation; continuation = nil; lock.unlock()
        current?.resume(returning: value)
    }
}
