import Foundation

protocol AIUsageServing {
    func refresh(_ kind: AIUsageKind) async throws -> AIUsageRecord
    func credentialStatus() async throws -> AIUsageCredentialStatus
    func connectOpenAI(_ credential: AIUsageCredential) async throws -> AIUsageRecord
    func configure(_ kind: AIUsageKind, token: String, organization: String?) async throws
    func disconnect(_ kind: AIUsageKind) async throws
}

struct LiveAIUsageService: AIUsageServing {
    func refresh(_ kind: AIUsageKind) async throws -> AIUsageRecord { try await AIUsageHelperClient.refresh(kind) }
    func credentialStatus() async throws -> AIUsageCredentialStatus {
        let response: (Data?, String?) = try await AIUsageHelperClient.call { proxy, finish in proxy.aiUsageCredentialStatus { finish(($0, $1)) } }
        if let error = response.1 { throw AIUsageError(rawValue: error) ?? .keychain }
        guard let data = response.0, data.count <= 8192,
              var status = try? JSONDecoder().decode(AIUsageCredentialStatus.self, from: data) else { throw AIUsageError.invalidData }
        // Upgrade the previous UI-owned DeepSeek item once, without exporting it to files or the agent.
        #if !MACO_TEST_HOST
        if !UserDefaults.standard.bool(forKey: "AIUsageWorkerCredentialsUpgraded") {
            let legacy = KeychainAIUsageSecrets()
            if !status.deepSeekConfigured, let key = try legacy.deepSeekKey() {
                try await configure(.deepSeek, token: key, organization: nil)
                status.deepSeekConfigured = true
            }
            UserDefaults.standard.set(true, forKey: "AIUsageWorkerCredentialsUpgraded")
            try? legacy.saveDeepSeekKey(nil)
        }
        #endif
        return status
    }
    func connectOpenAI(_ credential: AIUsageCredential) async throws -> AIUsageRecord {
        try credential.validate(for: .openAIAPI)
        let data = try JSONEncoder().encode(credential)
        let response: (Data?, String?) = try await AIUsageHelperClient.call { proxy, finish in proxy.connectOpenAISession(data) { finish(($0, $1)) } }
        if let error = response.1 { throw AIUsageError(rawValue: error) ?? .network }
        guard let data = response.0, data.count <= 256 * 1024,
              let value = try? JSONDecoder().decode(AIUsageRecord.self, from: data), value.kind == .openAIAPI,
              value.error == nil, value.snapshot?.manual == false, value.snapshot?.balances.isEmpty == false else { throw AIUsageError.invalidData }
        return value
    }
    func configure(_ kind: AIUsageKind, token: String, organization: String?) async throws {
        let credential = AIUsageCredential(token: token, organization: organization?.isEmpty == false ? organization : nil)
        try credential.validate(for: kind)
        let data = try JSONEncoder().encode(AIUsageConfiguration(kind: kind, credential: credential))
        let error: String? = try await AIUsageHelperClient.call { proxy, finish in proxy.configureAIUsage(data, reply: finish) }
        if let error { throw AIUsageError(rawValue: error) ?? .keychain }
    }
    func disconnect(_ kind: AIUsageKind) async throws {
        let error: String? = try await AIUsageHelperClient.call { proxy, finish in proxy.disconnectAIUsage(kind.rawValue, reply: finish) }
        if let error { throw AIUsageError(rawValue: error) ?? .keychain }
        if kind == .openAIAPI { await OpenAIWebsiteSessionStore.clear() }
    }
}
