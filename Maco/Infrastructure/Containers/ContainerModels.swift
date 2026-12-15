import Foundation

struct ContainerEnvironment: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let kind: String
    let endpoint: String
    let isCurrent: Bool
    let isLocal: Bool
    var message: String?
}
struct ContainerMount: Codable, Equatable {
    var type: String
    var name: String?
    var source: String
    var destination: String
    var readOnly: Bool
}
struct ContainerInstance: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var image: String
    var imageID: String = ""
    var state: String
    var status: String
    var project: String
    var service: String
    var ports: String
    var health: String?
    var exitCode: Int?
    var restartCount: Int?
    var oomKilled: Bool = false
    var mounts: [ContainerMount] = []
    var issues: [String] {
        var values: [String] = []
        if oomKilled { values.append("内存不足导致进程被终止") }
        if health == "unhealthy" { values.append("健康检查未通过") }
        if state == "restarting" { values.append("容器正在反复重启") }
        if let exitCode, exitCode != 0, state == "exited" { values.append("退出码 \(exitCode)") }
        if (restartCount ?? 0) > 3 { values.append("累计重启 \(restartCount!) 次") }
        return values
    }
}
struct ContainerMetric: Codable, Equatable {
    var id: String
    var cpuPercent: Double?
    var memoryBytes: Int64?
    var memoryLimit: Int64?
    var memoryPercent: Double?
    var networkIO: String
    var blockIO: String
    var pids: String
}
struct ContainerSnapshot: Codable {
    var updatedAt: Date
    var containers: [ContainerInstance]
    var metrics: [ContainerMetric] = []
    var warnings: [String] = []
    var truncated = false
}
struct ContainerLog: Codable {
    var containerID: String
    var text: String
    var updatedAt: Date
    var truncated: Bool
}
struct ContainerSpaceCategory: Codable, Identifiable {
    var id: String
    var name: String
    var totalCount: Int
    var activeCount: Int
    var bytes: Int64?
    var reclaimableBytes: Int64?
}
struct ContainerDiskImage: Codable {
    var path: String
    var logicalBytes: Int64
    var allocatedBytes: Int64
}
struct ContainerSpaceReport: Codable {
    var updatedAt: Date
    var categories: [ContainerSpaceCategory]
    var diskImage: ContainerDiskImage?
    var notices: [String]
}
struct ContainerCleanupCandidate: Codable, Identifiable {
    var id: String
    var category: String
    var name: String
    var project: String?
    var reason: String
}
struct ContainerCleanupPreview: Codable {
    var updatedAt: Date
    var candidates: [ContainerCleanupCandidate]
    var categories: [ContainerSpaceCategory]
    var retainedVolumeCount: Int
    var notices: [String]
}
struct ContainerJob: Codable, Identifiable {
    var id: UUID
    var environmentID: String
    var action: String
    var containerIDs: [String]
    var owner: String
    var project: String?
    var createdAt: Date
    var finishedAt: Date?
    var state: String
    var completed: Int = 0
    var results: [ContainerActionResult] = []
}
struct ContainerActionResult: Codable {
    var containerID: String
    var succeeded: Bool
    var message: String
}
struct ContainerRequest: Codable {
    enum Action: String, Codable { case environments, snapshot, logs, space, cleanupPreview, lifecycle, jobs }
    enum Lifecycle: String, Codable, CaseIterable { case start, stop, restart }
    var action: Action
    var environmentID: String?
    var containerID: String?
    var containerIDs: [String]?
    var project: String?
    var lifecycle: Lifecycle?
    var operationID: UUID?
    var confirmed: Bool?
    var owner: String? = nil
    var includeMetrics: Bool? = nil
    static let allowedFields: Set<String> = ["action", "environmentID", "containerID", "containerIDs", "project", "lifecycle", "operationID", "confirmed", "owner", "includeMetrics"]
}
struct ContainerResponse: Codable {
    var environments: [ContainerEnvironment]?
    var snapshot: ContainerSnapshot?
    var log: ContainerLog?
    var space: ContainerSpaceReport?
    var preview: ContainerCleanupPreview?
    var jobs: [ContainerJob]?
}
struct ContainerFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}
protocol ContainerProviding {
    func request(_ request: ContainerRequest) async throws -> ContainerResponse
}

@objc protocol MacoContainerXPC {
    func containerRequest(_ data: Data, reply: @escaping (Data?, String?) -> Void)
}

enum ContainerWire {
    static func encode<T: Encodable>(_ value: T) throws -> Data { let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; return try encoder.encode(value) }
    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T { let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601; return try decoder.decode(type, from: data) }
}
