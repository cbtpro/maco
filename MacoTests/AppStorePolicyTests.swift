import Foundation
import XCTest
@testable import Maco

#if MACO_APP_STORE
private actor StorePolicyFixture: WebManagementProviding {
    var calls = 0
    func read(_ resource: String) async throws -> Data { Data("{}".utf8) }
    func editAutomation(_ id: UUID?, edit: WebAutomationEdit?) async throws -> Data { Data("{}".utf8) }
    func runAutomation(_ id: UUID) async throws -> Data { Data("{}".utf8) }
    func fileOperation(_ command: WebFileCommand) async throws -> Data { Data("{}".utf8) }
    func containerOperation(_ request: ContainerRequest) async throws -> ContainerResponse { calls += 1; return .init(environments: []) }
}

final class AppStorePolicyTests: XCTestCase {
    func testAuthorizedContainerRequestCanReachBackend() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MacoStorePolicy-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try WebAccessStore(directory: directory)
        try await store.setEnabled(true, allowLAN: false)
        let issued = try await store.issue(.init(name: "Fixture", lifetime: 600, automation: false, files: false), administrator: true)
        let service = StorePolicyFixture()
        let router = WebManagementRouter(access: store, service: service, assets: directory, log: .init(directory: directory))
        let request = WebHTTPRequest(method: "POST", target: "/api/v1/containers/query",
            headers: ["host": "localhost:17863", "authorization": "Bearer " + issued.token, "content-type": "application/json"],
            body: Data("{\"action\":\"environments\"}".utf8), peerAddress: "127.0.0.1")
        let response = await router.handle(request)
        XCTAssertEqual(response.status, 200)
        let count = await service.calls
        XCTAssertEqual(count, 1)
    }
    func testContainerPermissionsRemainExplicit() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MacoStorePolicy-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try WebAccessStore(directory: directory)
        let grant = try await store.issue(.init(name: "Fixture", lifetime: 600, automation: false, files: false, containersRead: true))
        XCTAssertTrue(grant.access.permissions.contains(.containersRead))
        XCTAssertFalse(grant.access.permissions.contains(.containersManage))
    }
    func testNativeClientAndSkillDeclareTheSameDistributionPolicy() async throws {
        XCTAssertTrue(DistributionCapabilities.containersAvailable)
        XCTAssertFalse(DistributionCapabilities.controlsOtherApplications)
        do { _ = try await ContainerHelperClient().request(.init(action: .environments)); XCTFail("Client reached XPC") }
        catch let error as ContainerFailure { XCTAssertTrue(error.localizedDescription.contains("测试宿主")) }
        let grant = WebAccessGrant(name: "Fixture", digest: String(repeating: "a", count: 64), permissions: [.read], createdAt: Date(), expiresAt: Date().addingTimeInterval(600))
        let summary = WebAccessSummary(grant)
        XCTAssertEqual(summary.containerOperationsAvailable, true)
        let skill = WebSkillDocument.render(host: "localhost:17863", token: "fixture-only", grant: grant)
        XCTAssertFalse(skill.contains("Unavailable in the App Store build"))
        XCTAssertTrue(skill.contains("\"action\":\"lifecycle\""))
    }
}
#endif
