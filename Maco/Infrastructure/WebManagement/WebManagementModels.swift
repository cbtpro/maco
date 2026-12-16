import Foundation

enum WebPermission: String, Codable, CaseIterable {
    case read, automation, files, administrator, containersRead, containersManage
}
struct WebAccessGrant: Codable, Identifiable {
    var id = UUID()
    var name: String
    var digest: String
    var permissions: Set<WebPermission>
    var createdAt: Date
    var expiresAt: Date
}
struct WebAccessSummary: Codable, Identifiable {
    let containerOperationsAvailable: Bool?
    let containerUnavailableReason: String?
    let id: UUID
    let name: String
    let permissions: Set<WebPermission>
    let expiresAt: Date
    init(_ grant: WebAccessGrant) {
        containerOperationsAvailable = DistributionCapabilities.containersAvailable
        containerUnavailableReason = nil
        id = grant.id; name = grant.name; permissions = grant.permissions; expiresAt = grant.expiresAt
    }
}
struct WebServiceConfiguration: Codable {
    var version = 1
    var enabled = false
    var allowLAN = false
    var grants: [WebAccessGrant] = []
}
struct WebServiceStatus: Codable {
    var enabled: Bool
    var listening: Bool
    var allowLAN: Bool
    var addresses: [String]
    var error: String?
}
struct WebTokenRequest: Codable {
    var name: String
    var lifetime: TimeInterval
    var automation: Bool
    var files: Bool
    var containersRead: Bool? = nil
    var containersManage: Bool? = nil
    static let allowedFields: Set<String> = ["name", "lifetime", "automation", "files", "containersRead", "containersManage"]
}
struct WebIssuedToken: Codable {
    var access: WebAccessSummary
    var token: String
}
struct WebAutomationEdit: Codable {
    var name: String
    var interval: TimeInterval
    var enabled: Bool
    var kind: ScheduledBackgroundTask.Kind?
    static let allowedFields: Set<String> = ["name", "interval", "enabled", "kind"]
}
/// No filesystem paths, bookmarks or command strings are accepted from HTTP callers.
struct WebFileCommand: Codable {
    enum Action: String, Codable {
        case catalog, history, jobs, prepareMigration, prepareRestore, prepareCleanup, commit, pause, resume, cancel
    }
    var action: Action
    var itemID: String?
    var targetID: String?
    var method: String?
    var jobID: UUID?
    var confirmed: Bool?
    var ownerID: UUID?
    static let allowedFields: Set<String> = ["action", "itemID", "targetID", "method", "jobID", "confirmed", "ownerID"]
}
struct WebManagementFailure: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { message }
    static let invalid = Self(status: 400, message: "请求无效，请检查参数。")
}

protocol WebManagementProviding {
    func read(_ resource: String) async throws -> Data
    func editAutomation(_ id: UUID?, edit: WebAutomationEdit?) async throws -> Data
    func runAutomation(_ id: UUID) async throws -> Data
    func fileOperation(_ command: WebFileCommand) async throws -> Data
    func containerOperation(_ request: ContainerRequest) async throws -> ContainerResponse
}
extension WebManagementProviding {
    func containerOperation(_ request: ContainerRequest) async throws -> ContainerResponse {
        throw WebManagementFailure(status: 503, message: "容器服务不可用。")
    }
}

enum WebJSON {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }
    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}
