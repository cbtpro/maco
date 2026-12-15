import Foundation

@MainActor
final class AIUsageViewModel: ObservableObject {
    static let shared = AIUsageViewModel()
    @Published private(set) var snapshots: [AIUsageKind: AIUsageSnapshot] = [:]
    @Published private(set) var errors: [AIUsageKind: String] = [:]
    @Published private(set) var cached: Set<AIUsageKind> = []
    @Published private(set) var refreshing = false
    @Published private(set) var saving = false
    @Published private(set) var credentials = AIUsageCredentialStatus()
    @Published private(set) var storageError: String?
    private let service: AIUsageServing
    private let cache: AIUsageCacheReading
    private var lastAttempt: Date?
    private var credentialRevision = 0
    private var recordTimes: [AIUsageKind: Date] = [:]

    init(service: AIUsageServing = LiveAIUsageService(), cache: AIUsageCacheReading = AIUsageCache()) {
        self.service = service; self.cache = cache
        readCache(initial: true)
    }
    var hasDeepSeekKey: Bool { credentials.deepSeekConfigured }
    var hasOpenAISession: Bool { credentials.openAIConfigured }

    func refresh(force: Bool = false) async {
        guard !refreshing, force || (lastAttempt.map({ Date().timeIntervalSince($0) >= 300 }) ?? true) else { return }
        refreshing = true; lastAttempt = Date()
        let revision = credentialRevision
        defer { refreshing = false }
        do {
            let value = try await service.credentialStatus()
            if revision == credentialRevision { credentials = value }
        }
        catch { storageError = (error as? AIUsageError ?? .keychain).localizedDescription }
        for kind in AIUsageKind.allCases where credentials.contains(kind) {
            do {
                let record = try await service.refresh(kind)
                guard !Task.isCancelled else { return }
                if revision == credentialRevision || kind == .subscription { apply(record) }
            } catch {
                guard !Task.isCancelled else { return }
                if revision == credentialRevision || kind == .subscription {
                    errors[kind] = (error as? AIUsageError ?? .network).localizedDescription
                    if snapshots[kind] != nil { cached.insert(kind) }
                }
            }
        }
    }
    func observe() async {
        while !Task.isCancelled {
            readCache()
            await refresh()
            do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
        }
    }
    func connectOpenAI(_ credential: AIUsageCredential) async throws {
        guard !saving else { throw AIUsageError.busy }
        saving = true; defer { saving = false }
        let record = try await service.connectOpenAI(credential)
        credentialRevision += 1
        credentials.openAIConfigured = true; credentials.openAIOrganization = credential.organization
        apply(record)
        OperationLog.shared.write("ai_usage.account_connected", fields: ["provider": "openaiAPI"])
    }
    func configure(_ kind: AIUsageKind, token: String, organization: String = "") async throws {
        guard !saving else { throw AIUsageError.busy }
        saving = true; defer { saving = false }
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines), organization = organization.trimmingCharacters(in: .whitespacesAndNewlines)
        try await service.configure(kind, token: token, organization: organization.isEmpty ? nil : organization)
        credentialRevision += 1
        if kind == .openAIAPI { credentials.openAIConfigured = true; credentials.openAIOrganization = organization.isEmpty ? nil : organization }
        if kind == .deepSeek { credentials.deepSeekConfigured = true }
        snapshots[kind] = nil; errors[kind] = nil; cached.remove(kind)
        lastAttempt = nil; readCache()
        OperationLog.shared.write("ai_usage.credentials_saved", fields: ["provider": kind.rawValue])
    }
    func disconnect(_ kind: AIUsageKind) async throws {
        guard !saving else { throw AIUsageError.busy }
        saving = true; defer { saving = false }
        try await service.disconnect(kind)
        credentialRevision += 1
        if kind == .openAIAPI { credentials.openAIConfigured = false; credentials.openAIOrganization = nil }
        if kind == .deepSeek { credentials.deepSeekConfigured = false }
        snapshots[kind] = nil; errors[kind] = nil; cached.remove(kind); readCache()
        OperationLog.shared.write("ai_usage.disconnected", fields: ["provider": kind.rawValue])
    }
    private func readCache(initial: Bool = false) {
        do {
            for record in try cache.loadRecords().values where initial || record.attemptedAt != recordTimes[record.kind] {
                apply(record, initial: initial)
                if record.kind == .openAIAPI { credentials.openAIConfigured = record.credentialRevision != nil }
                if record.kind == .deepSeek { credentials.deepSeekConfigured = record.credentialRevision != nil }
            }
            storageError = nil
        } catch { storageError = "本地额度缓存无法读取，原文件已保留，请检查应用数据目录。" }
    }
    private func apply(_ record: AIUsageRecord, initial: Bool = false) {
        recordTimes[record.kind] = record.attemptedAt
        snapshots[record.kind] = record.snapshot?.manual == true ? nil : record.snapshot
        errors[record.kind] = record.error?.localizedDescription
        if initial || record.error != nil { cached.insert(record.kind) } else { cached.remove(record.kind) }
    }
}
