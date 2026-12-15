import Foundation

private final class AIUsageRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

protocol AIUsageNetworking {
    func fetch(_ kind: AIUsageKind, credential: AIUsageCredential) async throws -> AIUsageSnapshot
}

struct AIUsageNetworkClient: AIUsageNetworking {
    static func request(_ kind: AIUsageKind, credential: AIUsageCredential) throws -> URLRequest {
        try credential.validate(for: kind)
        let url: URL
        switch kind {
        case .openAIAPI: url = URL(string: "https://api.openai.com/v1/dashboard/billing/credit_grants")!
        case .deepSeek: url = URL(string: "https://api.deepseek.com/user/balance")!
        case .subscription: throw AIUsageError.invalidData
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer " + credential.token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if kind == .openAIAPI, let organization = credential.organization, !organization.isEmpty {
            request.setValue(organization, forHTTPHeaderField: "OpenAI-Organization")
        }
        request.timeoutInterval = 12
        return request
    }

    static func check(status: Int, kind: AIUsageKind) throws {
        if [401, 403].contains(status) { throw kind == .openAIAPI ? AIUsageError.sessionExpired : .unauthorized }
        if status == 429 { throw AIUsageError.rateLimited }
        if kind == .openAIAPI, [404, 410].contains(status) { throw AIUsageError.unsupportedBilling }
        guard status == 200 else { throw AIUsageError.network }
    }

    func fetch(_ kind: AIUsageKind, credential: AIUsageCredential) async throws -> AIUsageSnapshot {
        let request = try Self.request(kind, credential: credential)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.urlCache = nil
        config.timeoutIntervalForResource = 13
        let session = URLSession(configuration: config, delegate: AIUsageRedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (stream, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw AIUsageError.invalidData }
            try Self.check(status: http.statusCode, kind: kind)
            var data = Data()
            for try await byte in stream {
                guard data.count < 256 * 1024 else { throw AIUsageError.invalidData }
                data.append(byte)
            }
            return try kind == .openAIAPI ? AIUsageDecoding.openAI(data) : AIUsageDecoding.deepSeek(data)
        } catch let error as AIUsageError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw AIUsageError.network }
    }
}
