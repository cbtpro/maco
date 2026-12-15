import Darwin
import Foundation
import XCTest
@testable import Maco

private actor SecurityFixtureService: WebManagementProviding {
    var writes = 0
    var readDelay: UInt64 = 0
    func setReadDelay(_ value: UInt64) { readDelay = value }
    func read(_ resource: String) async throws -> Data {
        if readDelay > 0 { try await Task.sleep(nanoseconds: readDelay) }
        return Data("{}".utf8)
    }
    func editAutomation(_ id: UUID?, edit: WebAutomationEdit?) async throws -> Data { writes += 1; return Data("{}".utf8) }
    func runAutomation(_ id: UUID) async throws -> Data { writes += 1; return Data("{}".utf8) }
    func fileOperation(_ command: WebFileCommand) async throws -> Data { writes += 1; return Data("{}".utf8) }
    func containerOperation(_ request: ContainerRequest) async throws -> ContainerResponse { writes += 1; return .init(environments: []) }
}
final class SecurityHardeningTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("MacoSecurityTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    private func request(_ target: String, token: String, method: String = "GET", body: String = "", peer: String? = "127.0.0.1", extra: [String:String] = [:]) -> WebHTTPRequest {
        var headers = ["host":"127.0.0.1:17863", "authorization":"Bearer " + token, "content-type":"application/json"]
        headers.merge(extra) { _, new in new }
        return .init(method: method, target: target, headers: headers, body: Data(body.utf8), peerAddress: peer)
    }
    func testPlatformTokenGenerationHashingAndComparison() throws {
        let tokens = try (0..<100).map { _ in try SecurityPrimitives.opaqueToken() }
        XCTAssertEqual(Set(tokens).count, 100)
        XCTAssertTrue(tokens.allSatisfy(SecurityPrimitives.validToken))
        XCTAssertTrue(SecurityPrimitives.validDigest(SecurityPrimitives.digest(tokens[0])))
        XCTAssertTrue(SecurityPrimitives.constantTimeEqual(SecurityPrimitives.digest(tokens[0]), SecurityPrimitives.digest(tokens[0])))
        XCTAssertFalse(SecurityPrimitives.constantTimeEqual(SecurityPrimitives.digest(tokens[0]), SecurityPrimitives.digest(tokens[1])))
        XCTAssertFalse(SecurityPrimitives.constantTimeEqual("a", "aa"))
        XCTAssertFalse(SecurityPrimitives.validToken(String(repeating: "a", count: 42) + "\n"))
        XCTAssertFalse(SecurityInput.displayName("safe\u{202E}evil"))
        XCTAssertFalse(SecurityInput.displayName("safe\u{2028}evil"))
        XCTAssertFalse(SecurityInput.displayName("   "))
    }
    func testJSONRejectsDuplicatesIncludingEscapedNamesAndNestedValues() throws {
        for value in [#"{"a":1,"a":2}"#, #"{"a":1,"\u0061":2}"#, #"{"a":[{"id":1,"id":2}]}"#] {
            XCTAssertThrowsError(try SecurityInput.jsonObject(Data(value.utf8)))
        }
        let good = #"{"a":[{"id":"quote\"comma,braces{}"},{"id":2}],"b":{"id":3}}"#
        XCTAssertEqual(try SecurityInput.jsonObject(Data(good.utf8)).count, 2)
        XCTAssertThrowsError(try SecurityInput.jsonObject(Data(#"{"shell":"whoami"}"#.utf8), allowedKeys: ["action"]))
    }
    func testJSONRejectsNestingAndByteBombsButAllowsBracesInsideStrings() throws {
        let deep = "{\"a\":" + String(repeating: "[", count: 24) + "0" + String(repeating: "]", count: 24) + "}"
        XCTAssertThrowsError(try SecurityInput.jsonObject(Data(deep.utf8)))
        XCTAssertThrowsError(try SecurityInput.jsonObject(Data(repeating: 65, count: 65537)))
        XCTAssertNoThrow(try SecurityInput.jsonObject(JSONSerialization.data(withJSONObject: ["value":String(repeating: "{}[]", count: 1000)])))
    }
    func testCanonicalHTTPPathsAndStrictHostAddressParsing() throws {
        for path in ["//attacker/api", "/api/%2faccess", "/api/../access", "/api//v1/system", "/api\\v1", "/api/v1/system\t", "/ai/skill.md?token=%GG"] {
            XCTAssertFalse(WebRequestSecurity.canonicalTarget(path), path)
            let raw = "GET \(path) HTTP/1.1\r\nHost: 127.0.0.1:17863\r\n\r\n"
            XCTAssertThrowsError(try WebHTTPRequest.parse(Data(raw.utf8)), path)
        }
        for host in ["192.168.+1.1:17863", "192.168.001.1:17863", "10.0.0.-0:17863", "10.0.0.1.evil:17863"] { XCTAssertFalse(WebManagementRouter.validHost(host, allowLAN: true)) }
        XCTAssertTrue(WebManagementRouter.validHost("192.168.1.2:17863", allowLAN: true))
        XCTAssertFalse(WebRequestSecurity.loopbackPeer(nil))
        XCTAssertFalse(WebRequestSecurity.loopbackPeer("127.0.0.1.evil"))
    }
    func testAmbiguousCredentialsAndCredentialsOnPublicURLsAreRejected() async throws {
        let store = try WebAccessStore(directory: root); try await store.setEnabled(true, allowLAN: false)
        let issued = try await store.issue(.init(name: "Fixture", lifetime: 600, automation: false, files: false))
        let router = WebManagementRouter(access: store, service: SecurityFixtureService(), assets: root, log: .init(directory: root.appendingPathComponent("Logs")))
        for path in ["/?token=" + issued.token, "/app.js?token=" + issued.token, "/ai/skill.md?token=" + issued.token, "/api/v1/system?api_key=secret"] {
            let value = await router.handle(request(path, token: issued.token)); XCTAssertEqual(value.status, 400)
        }
        let lower = await router.handle(request("/api/v1/session", token: issued.token, extra: ["authorization":"bearer " + issued.token]))
        XCTAssertEqual(lower.status, 200)
    }
    func testRemoteAdministratorDeniedEvenWithSpoofedHostAndForwardedHeaders() async throws {
        let store = try WebAccessStore(directory: root); try await store.setEnabled(true, allowLAN: true)
        let token = try await store.issue(.init(name: "Browser", lifetime: 600, automation: true, files: true), administrator: true).token
        let service = SecurityFixtureService(), router = WebManagementRouter(access: store, service: service, assets: root, log: .init(directory: root.appendingPathComponent("Logs")))
        for peer in [Optional("192.168.1.9"), nil] {
            let value = await router.handle(request("/api/v1/access", token: token, peer: peer, extra: ["x-forwarded-for":"127.0.0.1"]))
            XCTAssertEqual(value.status, 403)
        }
        let local = await router.handle(request("/api/v1/access", token: token)); XCTAssertEqual(local.status, 200)
        let writes = await service.writes; XCTAssertEqual(writes, 0)
    }
    func testExplicitRemoteAICapabilitiesRemainValidAndUnknownFieldsNeverReachService() async throws {
        let store = try WebAccessStore(directory: root); try await store.setEnabled(true, allowLAN: true)
        let issued = try await store.issue(.init(name: "AI", lifetime: 600, automation: true, files: true, containersRead: true))
        let service = SecurityFixtureService(), router = WebManagementRouter(access: store, service: service, assets: root, log: .init(directory: root.appendingPathComponent("Logs")))
        let valid = await router.handle(request("/api/v1/automations/" + UUID().uuidString + "/run", token: issued.token, method: "POST", body: "{}", peer: "192.168.1.9"))
        XCTAssertEqual(valid.status, 202)
        for body in [#"{"action":"prepareCleanup","sourcePath":"/tmp/unsafe"}"#, #"{"action":"commit","confirmed":true,"confirmed":false}"#] {
            let invalid = await router.handle(request("/api/v1/files/command", token: issued.token, method: "POST", body: body))
            XCTAssertEqual(invalid.status, 400)
        }
        let writes = await service.writes; XCTAssertEqual(writes, 1)
    }
    func testAuthenticationFloodDoesNotLockOutValidToken() async throws {
        let store = try WebAccessStore(directory: root); try await store.setEnabled(true, allowLAN: false)
        let token = try await store.issue(.init(name: "Fixture", lifetime: 600, automation: false, files: false)).token
        let router = WebManagementRouter(access: store, service: SecurityFixtureService(), assets: root, log: .init(directory: root.appendingPathComponent("Logs")))
        var response = WebHTTPResponse.error(500, "fixture")
        for _ in 0..<9 { response = await router.handle(request("/api/v1/system", token: String(repeating: "a", count: 43))) }
        XCTAssertEqual(response.status, 429); XCTAssertTrue(String(decoding: response.wire, as: UTF8.self).contains("Retry-After: 2"))
        let valid = await router.handle(request("/api/v1/session", token: token)); XCTAssertEqual(valid.status, 200)
    }
    func testBoundedRateLimiterUsesMonotonicWindowsAndBoundsMemory() {
        var limiter = SecurityRateLimiter(maximumKeys: 2)
        XCTAssertTrue(limiter.admit("a", limit: 1, interval: 1, now: 10))
        XCTAssertFalse(limiter.admit("a", limit: 1, interval: 1, now: 10.5))
        XCTAssertTrue(limiter.admit("a", limit: 1, interval: 1, now: 11))
        _ = limiter.admit("b", limit: 1, interval: 1, now: 12)
        _ = limiter.admit("c", limit: 1, interval: 1, now: 13)
        XCTAssertEqual(limiter.retainedKeys, 2)
    }
    func testSecurityResponseHeadersAndHeaderInjectionProtection() {
        let value = WebHTTPResponse(type: "text/plain\r\nInjected: yes", body: Data())
        let wire = String(decoding: value.wire, as: UTF8.self)
        XCTAssertFalse(wire.contains("Injected: yes")); XCTAssertTrue(wire.contains("Content-Type: application/octet-stream"))
        for header in ["X-Frame-Options: DENY", "object-src 'none'", "Cross-Origin-Opener-Policy: same-origin", "Permissions-Policy: camera=()"] { XCTAssertTrue(wire.contains(header)) }
    }
    func testConcurrencyGateKeepsLocalAdministratorRevocationAvailable() async throws {
        let store = try WebAccessStore(directory: root); try await store.setEnabled(true, allowLAN: false)
        let token = try await store.issue(.init(name: "Reader", lifetime: 600, automation: false, files: false)).token
        let admin = try await store.issue(.init(name: "Browser", lifetime: 600, automation: false, files: false), administrator: true).token
        let service = SecurityFixtureService(); await service.setReadDelay(100_000_000)
        let router = WebManagementRouter(access: store, service: service, assets: root, log: .init(directory: root.appendingPathComponent("Logs")))
        await withTaskGroup(of: Int.self) { group in
            for _ in 0..<12 { group.addTask { await router.handle(self.request("/api/v1/system", token: token)).status } }
            try? await Task.sleep(nanoseconds: 10_000_000)
            let control = await router.handle(request("/api/v1/access", token: admin))
            XCTAssertEqual(control.status, 200)
            var statuses: [Int] = []; for await status in group { statuses.append(status) }
            XCTAssertTrue(statuses.contains(429)); XCTAssertTrue(statuses.contains(200))
        }
    }
    func testAuditRedactsQuotedSecretsAndPrefixesAtTruncationBoundary() {
        let secret = String(repeating: "Q", count: 43)
        XCTAssertFalse(SecurityAudit.text(String(repeating: "x", count: 4080) + " " + secret).contains(String(secret.prefix(12))))
        XCTAssertFalse(SecurityAudit.text(#"failure {"password":"two private words"}"#).contains("private words"))
        let object = SecurityAudit.fields([secret:"value"])
        XCTAssertFalse(object.keys.contains(secret))
    }
    func testAuditLockHasABoundedWait() throws {
        let file = SecurePrivateFile(directory: root)
        try file.append(Data("first\n".utf8), to: "migration.log", rotatingAt: 1000)
        let fd = open(root.appendingPathComponent(".maco-audit.lock").path, O_RDWR | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(fd, 0); defer { flock(fd, LOCK_UN); close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        let start = ProcessInfo.processInfo.systemUptime
        XCTAssertThrowsError(try file.append(Data("second\n".utf8), to: "migration.log", rotatingAt: 1000))
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 1)
    }
    func testXPCRequirementRejectsOversizedComponents() {
        XCTAssertNil(BackgroundClientIdentity.requirement(identifier: String(repeating: "a", count: 256), team: "TEAM123"))
        XCTAssertNil(BackgroundClientIdentity.requirement(identifier: "com.example.app", team: String(repeating: "A", count: 33)))
    }
    func testPrivateAtomicStoragePermissionsAndReadLimits() throws {
        let file = SecurePrivateFile(directory: root.appendingPathComponent("Private"))
        try file.write(Data("first".utf8), to: "config.json", maximumBytes: 100)
        try file.write(Data("second".utf8), to: "config.json", maximumBytes: 100)
        XCTAssertEqual(try file.read("config.json", maximumBytes: 100), Data("second".utf8))
        XCTAssertThrowsError(try file.read("config.json", maximumBytes: 2))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.directory.path)[.posixPermissions] as? NSNumber, NSNumber(value: 0o700))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.directory.appendingPathComponent("config.json").path)[.posixPermissions] as? NSNumber, NSNumber(value: 0o600))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: file.directory.path).contains(where: { $0.hasPrefix(".maco-secure-") }))
    }
    func testPrivateStorageRejectsSymlinksHardLinksAndFIFOsWithoutTouchingTarget() throws {
        let outside = root.appendingPathComponent("outside"), file = SecurePrivateFile(directory: root.appendingPathComponent("Private"))
        let bytes = Data("keep-exactly".utf8); try bytes.write(to: outside)
        try FileManager.default.createDirectory(at: file.directory, withIntermediateDirectories: true)
        let url = file.directory.appendingPathComponent("config.json")
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: outside)
        XCTAssertThrowsError(try file.write(Data("bad".utf8), to: "config.json", maximumBytes: 100))
        XCTAssertThrowsError(try file.read("config.json", maximumBytes: 100))
        try FileManager.default.removeItem(at: url)
        try FileManager.default.linkItem(at: outside, to: url)
        XCTAssertThrowsError(try file.append(Data("bad".utf8), to: "config.json", rotatingAt: 100))
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(mkfifo(url.path, 0o600), 0)
        XCTAssertThrowsError(try file.read("config.json", maximumBytes: 100))
        XCTAssertEqual(try Data(contentsOf: outside), bytes)
    }
    func testPrivateDirectoryLinkCannotEscapeThroughExistingChild() throws {
        let real = root.appendingPathComponent("real"), linked = root.appendingPathComponent("linked")
        try FileManager.default.createDirectory(at: real.appendingPathComponent("child"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: real)
        XCTAssertThrowsError(try SecurePrivateFile(directory: linked.appendingPathComponent("child")).write(Data(), to: "new", maximumBytes: 10))
        XCTAssertFalse(FileManager.default.fileExists(atPath: real.appendingPathComponent("child/new").path))
    }
    func testLogsRedactCredentialsIncludingHistoricalStructuredAndUnparsedRecords() throws {
        let log = OperationLog(directory: root)
        let secret = String(repeating: "Q", count: 43)
        XCTAssertTrue(log.write("fixture.failed", fields: ["password":"plain-secret", "nested":["Authorization":"Bearer " + secret], "message":"url?token=short-secret sk-abcdefghijk", "safe":"preserve", "blob":Data([1,2,3])]))
        let text = try String(contentsOf: log.url)
        for sensitive in ["plain-secret", secret, "short-secret", "sk-abcdefghijk"] { XCTAssertFalse(text.contains(sensitive)) }
        XCTAssertTrue(text.contains("preserve"))
        let old = #"{"event":"old.failed","password":"old-private","message":"Bearer oldcredential"}"# + "\n" + "unparsed token=legacy-private\n"
        try Data(old.utf8).write(to: log.url)
        let entries = try OperationLogReader(url: log.url).read().entries
        XCTAssertEqual(entries.count, 2)
        XCTAssertFalse(entries.map(\.raw).joined().contains("old-private"))
        XCTAssertFalse(entries.map(\.raw).joined().contains("legacy-private"))
    }
    func testAuditWriterRejectsLinkedFileAndKeepsOriginalData() throws {
        let outside = root.appendingPathComponent("outside"), bytes = Data("keep".utf8)
        try bytes.write(to: outside)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("migration.log"), withDestinationURL: outside)
        XCTAssertFalse(OperationLog(directory: root).write("fixture"))
        XCTAssertEqual(try Data(contentsOf: outside), bytes)
    }
}
