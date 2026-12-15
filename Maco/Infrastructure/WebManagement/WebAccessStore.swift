import Foundation

/// Only capability hashes are persisted. Losing a copied URL requires issuing a new token.
actor WebAccessStore {
    private let file: URL
    private var state: WebServiceConfiguration
    init(directory: URL) throws {
        file = directory.appendingPathComponent("web-access.json")
        if let data = try SecurePrivateFile(directory: directory).read("web-access.json", maximumBytes: 128 * 1024) {
            state = try JSONDecoder().decode(WebServiceConfiguration.self, from: data)
            guard state.version == 1, state.grants.count <= 32,
                  Set(state.grants.map(\.id)).count == state.grants.count,
                  state.grants.allSatisfy({ SecurityPrimitives.validDigest($0.digest) && SecurityInput.displayName($0.name) && $0.permissions.contains(.read) && $0.createdAt.timeIntervalSince1970.isFinite && $0.expiresAt.timeIntervalSince1970.isFinite && $0.expiresAt > $0.createdAt }) else { throw WebManagementFailure.invalid }
        } else { state = .init() }
    }
    func configuration() -> WebServiceConfiguration { state }
    func setEnabled(_ enabled: Bool, allowLAN: Bool) throws {
        var next = state; next.enabled = enabled; next.allowLAN = allowLAN; try save(next)
    }
    func issue(_ request: WebTokenRequest, administrator: Bool = false, now: Date = Date()) throws -> WebIssuedToken {
        let name = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SecurityInput.displayName(name),
              request.lifetime.isFinite, (300...604800).contains(request.lifetime) else { throw WebManagementFailure.invalid }
        let token = try SecurityPrimitives.opaqueToken()
        var permissions: Set<WebPermission> = [.read]
        if request.automation { permissions.insert(.automation) }
        if request.files { permissions.insert(.files) }
        if request.containersRead == true || request.containersManage == true { permissions.insert(.containersRead) }
        if request.containersManage == true { permissions.insert(.containersManage) }
        if administrator { permissions.insert(.administrator) }
        let grant = WebAccessGrant(name: name, digest: SecurityPrimitives.digest(token), permissions: permissions, createdAt: now, expiresAt: now.addingTimeInterval(request.lifetime))
        var next = state; next.grants.removeAll { $0.expiresAt <= now }
        // Browser launches replace previous browser grants instead of exhausting the AI token limit.
        if administrator { next.grants.removeAll { $0.permissions.contains(.administrator) } }
        guard next.grants.count < 32, administrator || next.grants.filter({ !$0.permissions.contains(.administrator) }).count < 31 else { throw WebManagementFailure(status: 409, message: "令牌过多，请先撤销不用的令牌。") }
        next.grants.append(grant); try save(next)
        return .init(access: .init(grant), token: token)
    }
    func authenticate(_ token: String, now: Date = Date()) -> WebAccessGrant? {
        guard SecurityPrimitives.validToken(token) else { return nil }
        let value = SecurityPrimitives.digest(token)
        return state.grants.first { grant in
            SecurityPrimitives.constantTimeEqual(value, grant.digest) && grant.expiresAt > now
        }
    }
    func summaries(now: Date = Date()) -> [WebAccessSummary] { state.grants.filter { $0.expiresAt > now }.map(WebAccessSummary.init) }
    func revoke(_ id: UUID) throws { var next = state; next.grants.removeAll { $0.id == id }; try save(next) }
    private func save(_ next: WebServiceConfiguration) throws {
        try SecurePrivateFile(directory: file.deletingLastPathComponent()).write(JSONEncoder().encode(next), to: file.lastPathComponent, maximumBytes: 128 * 1024)
        state = next
    }
}
