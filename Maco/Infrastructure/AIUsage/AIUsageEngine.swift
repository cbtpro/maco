import Foundation

/// Shared transactions for the UI helper and the login agent helper. Locks are per provider and cross-process.
struct AIUsageEngine {
    let cache: AIUsageCache
    let credentials: AIUsageCredentialStoring
    var network: AIUsageNetworking = AIUsageNetworkClient()
    var subscription: () throws -> Data = CodexUsageQuery.read

    func status() throws -> AIUsageCredentialStatus {
        let openAI = try credentials.read(.openAIAPI)
        return .init(openAIConfigured: openAI != nil, deepSeekConfigured: try credentials.read(.deepSeek) != nil,
                     openAIOrganization: openAI?.organization)
    }
    func configure(_ config: AIUsageConfiguration) throws {
        try config.credential.validate(for: config.kind)
        let lease = try cache.lock(config.kind)
        defer { withExtendedLifetime(lease) {} }
        _ = try cache.load(config.kind) // Preserve corrupt input and stop before changing credentials.
        let previous = try credentials.read(config.kind)
        try credentials.write(config.credential, for: config.kind)
        do { try cache.saveLocked(.init(kind: config.kind, attemptedAt: Date(), credentialRevision: config.credential.revision)) }
        catch { try? credentials.write(previous, for: config.kind); throw AIUsageError.cacheWrite }
    }
    /// Verify the Dashboard session against the real balance endpoint before replacing a working account.
    func connectOpenAI(_ credential: AIUsageCredential) async throws -> AIUsageRecord {
        try credential.validate(for: .openAIAPI)
        let lease = try cache.lock(.openAIAPI)
        defer { withExtendedLifetime(lease) {} }
        _ = try cache.load(.openAIAPI)
        let snapshot = try await network.fetch(.openAIAPI, credential: credential)
        guard snapshot.kind == .openAIAPI, !snapshot.manual, !snapshot.balances.isEmpty else { throw AIUsageError.invalidData }
        let record = AIUsageRecord(kind: .openAIAPI, attemptedAt: Date(), snapshot: snapshot, credentialRevision: credential.revision)
        let previous = try credentials.read(.openAIAPI)
        try credentials.write(credential, for: .openAIAPI)
        do { try cache.saveLocked(record) }
        catch { try? credentials.write(previous, for: .openAIAPI); throw AIUsageError.cacheWrite }
        return record
    }
    func disconnect(_ kind: AIUsageKind) throws {
        guard kind != .subscription else { throw AIUsageError.invalidData }
        let lease = try cache.lock(kind)
        defer { withExtendedLifetime(lease) {} }
        _ = try cache.load(kind)
        let previous = try credentials.read(kind)
        try credentials.write(nil, for: kind)
        do { try cache.saveLocked(.init(kind: kind, attemptedAt: Date())) }
        catch { try? credentials.write(previous, for: kind); throw AIUsageError.cacheWrite }
    }
    func refresh(_ kind: AIUsageKind) async throws -> AIUsageRecord {
        let lease = try cache.lock(kind)
        defer { withExtendedLifetime(lease) {} }
        let old = try cache.load(kind)
        var record = old ?? .init(kind: kind, attemptedAt: Date())
        record.attemptedAt = Date()
        do {
            if kind == .subscription {
                record.snapshot = try AIUsageDecoding.subscription(subscription())
            } else {
                guard let credential = try credentials.read(kind) else {
                    record.snapshot = nil; record.credentialRevision = nil
                    throw kind == .openAIAPI ? AIUsageError.missingSession : .missingKey
                }
                if record.credentialRevision != credential.revision { record.snapshot = nil }
                record.credentialRevision = credential.revision
                record.snapshot = try await network.fetch(kind, credential: credential)
            }
            record.error = nil
        } catch is CancellationError { throw CancellationError() }
        catch CodexUsageQueryError.missing { record.error = .cliMissing }
        catch CodexUsageQueryError.timeout { record.error = .timeout }
        catch { record.error = error as? AIUsageError ?? (kind == .subscription ? .cliUnavailable : .network) }
        try cache.saveLocked(record)
        return record
    }
}
