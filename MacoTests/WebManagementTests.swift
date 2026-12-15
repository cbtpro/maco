import Foundation
import XCTest
@testable import Maco

private actor WebFixtureService: WebManagementProviding {
    var writes = 0
    var lastContainerOwner: String?
    var lastOwner: UUID?
    func read(_ resource: String) async throws -> Data { try WebJSON.encode(["resource": resource]) }
    func editAutomation(_ id: UUID?, edit: WebAutomationEdit?) async throws -> Data { writes += 1; return Data("{}".utf8) }
    func runAutomation(_ id: UUID) async throws -> Data { writes += 1; return Data("{}".utf8) }
    func containerOperation(_ request: ContainerRequest) async throws -> ContainerResponse { writes += 1; lastContainerOwner = request.owner; return .init(environments: []) }
    func fileOperation(_ command: WebFileCommand) async throws -> Data { writes += 1; lastOwner = command.ownerID; return Data("{}".utf8) }
}

final class WebManagementTests: XCTestCase {
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("MacoWebTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }
    private func store() throws -> WebAccessStore { try WebAccessStore(directory: directory) }
    private func request(_ path: String, token: String? = nil, method: String = "GET", body: Data = Data(), extra: [String: String] = [:]) -> WebHTTPRequest {
        var headers = ["host": "127.0.0.1:17863", "content-type": "application/json"]
        if let token { headers["authorization"] = "Bearer " + token }
        headers.merge(extra) { _, new in new }
        return .init(method: method, target: path, headers: headers, body: body, peerAddress: "127.0.0.1")
    }
    func testTokensAreHashedPersistedExpiredAndRevoked() async throws {
        let store = try store(), now = Date(timeIntervalSince1970: 2000)
        let issued = try await store.issue(.init(name: "AI", lifetime: 600, automation: true, files: false), now: now)
        XCTAssertEqual(issued.token.count, 43)
        let text = try String(contentsOf: directory.appendingPathComponent("web-access.json"))
        XCTAssertFalse(text.contains(issued.token))
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent("web-access.json").path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let restored = try self.store()
        let grant = await restored.authenticate(issued.token, now: now.addingTimeInterval(1))
        XCTAssertEqual(grant?.permissions, [.read, .automation])
        let expired = await restored.authenticate(issued.token, now: now.addingTimeInterval(600))
        XCTAssertNil(expired)
        try await restored.revoke(issued.access.id)
        let revoked = await restored.authenticate(issued.token, now: now)
        XCTAssertNil(revoked)
    }
    func testInvalidConfigurationIsPreserved() throws {
        let file = directory.appendingPathComponent("web-access.json"), value = Data("bad-json".utf8)
        try value.write(to: file)
        XCTAssertThrowsError(try store())
        XCTAssertEqual(try Data(contentsOf: file), value)
    }
    func testCorruptWebConfigurationOnlyDisablesWebController() async throws {
        let webDirectory = directory.appendingPathComponent("WebManagement")
        try FileManager.default.createDirectory(at: webDirectory, withIntermediateDirectories: true)
        let file = webDirectory.appendingPathComponent("web-access.json"), bytes = Data("corrupt".utf8)
        try bytes.write(to: file)
        let controller = WebManagementController(directory: directory, service: WebFixtureService())
        let status = try JSONDecoder().decode(WebServiceStatus.self, from: await controller.status())
        XCTAssertFalse(status.enabled); XCTAssertFalse(status.listening); XCTAssertNotNil(status.error)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
    func testRejectsSymlinkConfiguration() throws {
        let outside = directory.appendingPathComponent("outside")
        try Data("{}".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("web-access.json"), withDestinationURL: outside)
        XCTAssertThrowsError(try store())
    }
    func testTokenLimitsAndBrowserReplacement() async throws {
        let store = try store()
        for _ in 0..<5 { _ = try await store.issue(.init(name: "Browser", lifetime: 600, automation: true, files: true), administrator: true) }
        let list = await store.summaries(); XCTAssertEqual(list.count, 1)
        do { _ = try await store.issue(.init(name: "Bad", lifetime: .infinity, automation: false, files: false)); XCTFail("accepted infinite lifetime") } catch {}
    }
    func testAIFullTokenListStillAllowsNativeAdministratorRecovery() async throws {
        let store = try store()
        for _ in 0..<31 { _ = try await store.issue(.init(name: "AI", lifetime: 600, automation: false, files: false)) }
        do { _ = try await store.issue(.init(name: "overflow", lifetime: 600, automation: false, files: false)); XCTFail("reserve a slot for native management") } catch {}
        _ = try await store.issue(.init(name: "Browser", lifetime: 600, automation: true, files: true), administrator: true)
        _ = try await store.issue(.init(name: "Browser", lifetime: 600, automation: true, files: true), administrator: true)
        let grants = await store.summaries(); XCTAssertEqual(grants.count, 32)
    }
    func testReadOnlyTokenCannotMutateOrMintTokens() async throws {
        let store = try store(), service = WebFixtureService()
        try await store.setEnabled(true, allowLAN: false)
        let token = try await store.issue(.init(name: "Read", lifetime: 600, automation: false, files: false)).token
        let router = WebManagementRouter(access: store, service: service, assets: directory, log: .init(directory: directory))
        for path in ["/api/v1/access", "/api/v1/automations/" + UUID().uuidString + "/run"] {
            let response = await router.handle(request(path, token: token, method: "POST", body: Data("{}".utf8)))
            XCTAssertEqual(response.status, 403)
        }
        let command = WebFileCommand(action: .prepareCleanup, itemID: "npm")
        let response = await router.handle(request("/api/v1/files/command", token: token, method: "POST", body: try WebJSON.encode(command)))
        XCTAssertEqual(response.status, 403)
        let writes = await service.writes; XCTAssertEqual(writes, 0)
    }
    func testQueryTokenOnlyWorksForSkillAndRevocationAppliesImmediately() async throws {
        let store = try store(); try await store.setEnabled(true, allowLAN: false)
        let issued = try await store.issue(.init(name: "AI", lifetime: 600, automation: true, files: false))
        let router = WebManagementRouter(access: store, service: WebFixtureService(), assets: directory, log: .init(directory: directory))
        let skill = await router.handle(request("/ai/skill.md?token=" + issued.token))
        XCTAssertEqual(skill.status, 200)
        XCTAssertEqual(skill.type, "text/plain; charset=utf-8")
        let linkedSkill = await router.handle(request("/ai/skill.md?token=" + issued.token, extra: ["sec-fetch-site": "cross-site", "origin": "https://example.com"]))
        XCTAssertEqual(linkedSkill.status, 200, "Sharing a token-bearing read-only skill document must allow navigation from another site")
        XCTAssertTrue(String(decoding: skill.body, as: UTF8.self).contains("Authorization: Bearer " + issued.token))
        let queryAPI = await router.handle(request("/api/v1/system?token=" + issued.token))
        XCTAssertEqual(queryAPI.status, 400)
        try await store.revoke(issued.access.id)
        let revoked = await router.handle(request("/ai/skill.md?token=" + issued.token))
        XCTAssertEqual(revoked.status, 401)
    }
    func testNoAuthenticationNoPrivateData() async throws {
        let store = try store(); try await store.setEnabled(true, allowLAN: false)
        let router = WebManagementRouter(access: store, service: WebFixtureService(), assets: directory, log: .init(directory: directory))
        let result = await router.handle(request("/api/v1/system"))
        XCTAssertEqual(result.status, 401)
        try await store.setEnabled(false, allowLAN: false)
        let disabled = await router.handle(request("/api/v1/system")); XCTAssertEqual(disabled.status, 503)
    }
    func testHostAndOriginDefendBrowserRequests() async throws {
        let store = try store(); try await store.setEnabled(true, allowLAN: false)
        let issued = try await store.issue(.init(name: "AI", lifetime: 600, automation: true, files: true))
        let router = WebManagementRouter(access: store, service: WebFixtureService(), assets: directory, log: .init(directory: directory))
        for headers in [["host": "attacker.example:17863"], ["origin": "http://attacker.example"], ["sec-fetch-site": "cross-site"]] {
            let result = await router.handle(request("/api/v1/system", token: issued.token, extra: headers)); XCTAssertEqual(result.status, 403)
        }
        XCTAssertFalse(WebManagementRouter.validHost("192.168.1.5:17863", allowLAN: false))
        XCTAssertTrue(WebManagementRouter.validHost("192.168.1.5:17863", allowLAN: true))
        XCTAssertFalse(WebManagementRouter.validHost("8.8.8.8:17863", allowLAN: true))
        XCTAssertFalse(WebManagementRouter.validHost("127.0.0.1.evil:17863", allowLAN: true))
    }
    func testContainerPermissionsAreIndependentAndOwnerCannotBeSpoofed() async throws {
        let store = try store(), service = WebFixtureService()
        try await store.setEnabled(true, allowLAN: false)
        let router = WebManagementRouter(access: store, service: service, assets: directory, log: .init(directory: directory))
        let old = try await store.issue(.init(name: "Old", lifetime: 600, automation: true, files: true))
        let query = try WebJSON.encode(ContainerRequest(action: .environments))
        let forbidden = await router.handle(request("/api/v1/containers/query", token: old.token, method: "POST", body: query))
        XCTAssertEqual(forbidden.status, 403)
        let read = try await store.issue(.init(name: "Read", lifetime: 600, automation: false, files: false, containersRead: true))
        let allowed = await router.handle(request("/api/v1/containers/query", token: read.token, method: "POST", body: query))
        XCTAssertEqual(allowed.status, 200)
        let mutation = try WebJSON.encode(ContainerRequest(action: .lifecycle, owner: "spoofed"))
        let denied = await router.handle(request("/api/v1/containers/query", token: read.token, method: "POST", body: mutation))
        XCTAssertEqual(denied.status, 403)
        let manage = try await store.issue(.init(name: "Manage", lifetime: 600, automation: false, files: false, containersManage: true))
        XCTAssertTrue(manage.access.permissions.contains(.containersRead))
        let accepted = await router.handle(request("/api/v1/containers/query", token: manage.token, method: "POST", body: mutation))
        XCTAssertEqual(accepted.status, 202)
        let owner = await service.lastContainerOwner
        XCTAssertEqual(owner, "web:" + manage.access.id.uuidString)
    }

    func testFileOperationOwnerCannotBeSpoofedAndAuditOmitsToken() async throws {
        let store = try store(), service = WebFixtureService(); try await store.setEnabled(true, allowLAN: false)
        let issued = try await store.issue(.init(name: "AI", lifetime: 600, automation: false, files: true))
        let router = WebManagementRouter(access: store, service: service, assets: directory, log: .init(directory: directory))
        let command = WebFileCommand(action: .prepareCleanup, itemID: "npm", ownerID: UUID())
        let result = await router.handle(request("/api/v1/files/command", token: issued.token, method: "POST", body: try WebJSON.encode(command)))
        XCTAssertEqual(result.status, 202)
        let owner = await service.lastOwner; XCTAssertEqual(owner, issued.access.id)
        let log = try String(contentsOf: directory.appendingPathComponent("migration.log"))
        XCTAssertTrue(log.contains(issued.access.id.uuidString)); XCTAssertFalse(log.contains(issued.token)); XCTAssertFalse(log.contains("Bearer"))
    }
    func testParserHandlesSplitBodyAndRejectsAmbiguousFraming() throws {
        let head = "POST /api/v1/files/command HTTP/1.1\r\nHost: 127.0.0.1:17863\r\nContent-Length: 2\r\n\r\n"
        XCTAssertNil(try WebHTTPRequest.parse(Data((head + "{").utf8)))
        let complete = try XCTUnwrap(WebHTTPRequest.parse(Data((head + "{}").utf8)))
        XCTAssertEqual(complete.body, Data("{}".utf8))
        for value in [head + "{}extra", head.replacingOccurrences(of: "Content-Length: 2", with: "Content-Length: 2\r\nContent-Length: 2") + "{}", head.replacingOccurrences(of: "Content-Length: 2", with: "Transfer-Encoding: chunked") + "{}", head.replacingOccurrences(of: "Content-Length: 2", with: "Content-Length: +2") + "{}"] {
            XCTAssertThrowsError(try WebHTTPRequest.parse(Data(value.utf8)))
        }
        XCTAssertThrowsError(try WebHTTPRequest.parse(Data(repeating: 65, count: WebHTTPRequest.maximumHeader + 1)))
    }
    func testSecurityHeadersAndContentLength() {
        let response = WebHTTPResponse.error(401, "无权限")
        let wire = String(decoding: response.wire, as: UTF8.self)
        XCTAssertTrue(wire.contains("Content-Length: \(response.body.count)\r\n"))
        XCTAssertTrue(wire.contains("Cache-Control: no-store"))
        XCTAssertTrue(wire.contains("frame-ancestors 'none'"))
        XCTAssertTrue(wire.contains("Referrer-Policy: no-referrer"))
        XCTAssertFalse(wire.contains("Access-Control-Allow-Origin"))
    }
    func testPlanApprovalStartsAfterLongPreflightAndBindsOwnerAndState() {
        let now = Date(), owner = UUID()
        var job = WebFileJob(ownerID: owner, action: "prepareMigration")
        job.createdAt = now.addingTimeInterval(-1800)
        job.state = "ready"; job.preparedAt = now
        XCTAssertTrue(job.canCommit(owner: owner, now: now.addingTimeInterval(1)))
        XCTAssertFalse(job.canCommit(owner: UUID(), now: now.addingTimeInterval(1)))
        XCTAssertFalse(job.canCommit(owner: owner, now: now.addingTimeInterval(600)))
        job.state = "running"
        XCTAssertFalse(job.canCommit(owner: owner, now: now.addingTimeInterval(1)))
    }
    func testConcurrentWebAndSchedulerLogAdaptersDoNotLoseEvents() throws {
        let writers = [OperationLog(directory: directory), OperationLog(directory: directory)]
        DispatchQueue.concurrentPerform(iterations: 100) { index in writers[index % 2].write("web.fixture", fields: ["sequence": index]) }
        let data = try Data(contentsOf: directory.appendingPathComponent("migration.log"))
        let entries = try data.split(separator: 10).map { try JSONSerialization.jsonObject(with: Data($0)) as! [String: Any] }
        XCTAssertEqual(entries.count, 100)
        XCTAssertEqual(Set(entries.compactMap { $0["sequence"] as? Int }).count, 100)
    }
}
