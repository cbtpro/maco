import Foundation
import Security

protocol AIUsageSecretsProviding {
    func deepSeekKey() throws -> String?
    func saveDeepSeekKey(_ key: String?) throws
}

struct KeychainAIUsageSecrets: AIUsageSecretsProviding {
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "com.chenbitao.maco") + ".ai-usage",
         kSecAttrAccount as String: "deepseek-api-key"]
    }
    func deepSeekKey() throws -> String? {
        var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data, let key = String(data: data, encoding: .utf8) else { throw AIUsageError.keychain }
        return key
    }
    func saveDeepSeekKey(_ key: String?) throws {
        guard let key else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw AIUsageError.keychain }; return
        }
        let value = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var q = query; q[kSecValueData as String] = Data(key.utf8)
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw AIUsageError.keychain }
        } else if status != errSecSuccess { throw AIUsageError.keychain }
    }
}

protocol AIUsageCredentialStoring {
    func read(_ kind: AIUsageKind) throws -> AIUsageCredential?
    func write(_ credential: AIUsageCredential?, for kind: AIUsageKind) throws
}

/// Only the signed helper owns these items. Both UI and scheduler use XPC; the agent never receives a secret.
struct WorkerAIUsageCredentials: AIUsageCredentialStoring {
    private let service: String
    init(parentIdentifier: String) { service = parentIdentifier + ".ai-usage.worker" }
    private func query(_ kind: AIUsageKind) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: kind.rawValue,
         kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
    }
    func read(_ kind: AIUsageKind) throws -> AIUsageCredential? {
        var q = query(kind); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data,
              let value = try? JSONDecoder().decode(AIUsageCredential.self, from: data) else { throw AIUsageError.keychain }
        try value.validate(for: kind)
        return value
    }
    func write(_ credential: AIUsageCredential?, for kind: AIUsageKind) throws {
        guard kind != .subscription else { throw AIUsageError.invalidData }
        guard let credential else {
            let status = SecItemDelete(query(kind) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw AIUsageError.keychain }; return
        }
        try credential.validate(for: kind)
        let data = try JSONEncoder().encode(credential)
        let status = SecItemUpdate(query(kind) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(kind); q.removeValue(forKey: kSecUseAuthenticationUI as String)
            q[kSecValueData as String] = data
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw AIUsageError.keychain }
        } else if status != errSecSuccess { throw AIUsageError.keychain }
    }
}
