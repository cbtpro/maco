import Foundation
import JavaScriptCore
import XCTest
@testable import Maco

final class AIUsageDecodingTests: XCTestCase {
    func testSubscriptionUsesReturnedTierAndWindowsWithoutInventingFiveHourLimit() throws {
        let data = Data(#"{"rateLimits":{"planType":"prolite","limitId":"codex","primary":{"usedPercent":11,"windowDurationMins":10080,"resetsAt":1800000000},"secondary":null},"ordinaryUsageAllowed":false}"#.utf8)
        let value = try AIUsageDecoding.subscription(data)
        XCTAssertEqual(value.planTitle, "Pro Lite")
        XCTAssertEqual(value.windows.count, 1)
        XCTAssertEqual(value.windows.first?.durationMinutes, 10080)
        XCTAssertEqual(value.windows.first?.remainingPercent, 89)
        XCTAssertEqual(value.available, false)
        XCTAssertEqual(value.windows.first?.resetsAt, Date(timeIntervalSince1970: 1800000000))
    }

    func testSubscriptionSupportsMultipleBucketsAndMissingWindowsRemainUnknown() throws {
        let data = Data(#"{"rateLimits":{"planType":"plus","primary":null,"secondary":null},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":120,"windowDurationMins":300},"secondary":{"usedPercent":50,"windowDurationMins":10080}},"review":{"primary":{"usedPercent":0,"windowDurationMins":10080}}}}"#.utf8)
        let value = try AIUsageDecoding.subscription(data)
        XCTAssertEqual(value.windows.count, 3)
        XCTAssertEqual(value.windows.first?.remainingPercent, 0)
        let empty = try AIUsageDecoding.subscription(Data(#"{"rateLimits":{"planType":"enterprise"}}"#.utf8))
        XCTAssertTrue(empty.windows.isEmpty)
        XCTAssertEqual(empty.planTitle, "Enterprise")
    }

    func testDeepSeekKeepsCurrenciesSeparateAndPreservesZeroAndDebt() throws {
        let data = Data(#"{"is_available":false,"balance_infos":[{"currency":"CNY","total_balance":"0.00","granted_balance":"0","topped_up_balance":"0"},{"currency":"USD","total_balance":"-0.125","granted_balance":"0","topped_up_balance":"-0.125"}]}"#.utf8)
        let value = try AIUsageDecoding.deepSeek(data)
        XCTAssertEqual(value.balances.count, 2)
        XCTAssertEqual(value.balances[0].total, 0)
        XCTAssertEqual(value.balances[1].total, Decimal(string: "-0.125"))
        XCTAssertEqual(value.available, false)
        XCTAssertThrowsError(try AIUsageDecoding.deepSeek(Data(#"{"is_available":true,"balance_infos":[]}"#.utf8)))
        XCTAssertThrowsError(try AIUsageDecoding.deepSeek(Data(#"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"not money","granted_balance":"0","topped_up_balance":"0"}]}"#.utf8)))
    }

    func testMoneyRejectsMalformedNumbersRatherThanPartiallyParsing() {
        for text in ["", "1x", "NaN", "∞", "2,000", "1.2.3"] { XCTAssertNil(AIUsageDecoding.decimal(text)) }
        XCTAssertEqual(AIUsageDecoding.decimal(" 12.3456 "), Decimal(string: "12.3456"))
    }

    func testOpenAIRemainingBalanceIsDecodedExactlyAndNeverEstimatedFromCosts() throws {
        let value = try AIUsageDecoding.openAI(Data(#"{"total_available":23.456789,"total_granted":100,"total_used":999}"#.utf8))
        XCTAssertEqual(value.balances.first?.total, Decimal(string: "23.456789"))
        XCTAssertFalse(value.manual)
        XCTAssertEqual(try AIUsageDecoding.openAI(Data(#"{"total_available":0}"#.utf8)).balances.first?.total, 0)
        XCTAssertEqual(try AIUsageDecoding.openAI(Data(#"{"total_available":-0.125}"#.utf8)).balances.first?.total, Decimal(string: "-0.125"))
        for payload in [#"{"total_used":10,"total_granted":100}"#, #"{"total_available":null}"#, #"{"total_available":"invalid"}"#, "<html>Sign in</html>"] {
            XCTAssertThrowsError(try AIUsageDecoding.openAI(Data(payload.utf8)))
        }
    }

    func testRequestsUseFixedReadOnlyEndpointsRejectAPIKeysAndIsolateOrganization() throws {
        let credential = AIUsageCredential(token: "sess-fixture", organization: "org-fixture")
        let request = try AIUsageNetworkClient.request(.openAIAPI, credential: credential)
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/dashboard/billing/credit_grants")
        XCTAssertEqual(request.httpMethod, "GET"); XCTAssertNil(request.httpBody)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sess-fixture")
        XCTAssertEqual(request.value(forHTTPHeaderField: "OpenAI-Organization"), "org-fixture")
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertThrowsError(try AIUsageNetworkClient.request(.openAIAPI, credential: .init(token: "sk-proj-fixture")))
        XCTAssertThrowsError(try AIUsageNetworkClient.request(.openAIAPI, credential: .init(token: "sess-fixture", organization: "org-fixture\r\nInjected: true")))
        let deepSeek = try AIUsageNetworkClient.request(.deepSeek, credential: .init(token: "sk-fixture"))
        XCTAssertEqual(deepSeek.url?.host, "api.deepseek.com")
        XCTAssertNil(deepSeek.value(forHTTPHeaderField: "OpenAI-Organization"))
        for status in [401, 403] {
            XCTAssertThrowsError(try AIUsageNetworkClient.check(status: status, kind: .openAIAPI)) { XCTAssertEqual($0 as? AIUsageError, .sessionExpired) }
        }
        XCTAssertThrowsError(try AIUsageNetworkClient.check(status: 410, kind: .openAIAPI)) { XCTAssertEqual($0 as? AIUsageError, .unsupportedBilling) }
        XCTAssertThrowsError(try AIUsageNetworkClient.check(status: 429, kind: .openAIAPI)) { XCTAssertEqual($0 as? AIUsageError, .rateLimited) }
    }
}

final class AIUsageEngineTests: XCTestCase {
    func testRefreshAndFailureSharePersistentCacheWithoutExposingCredential() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = AIUsageCache(directory: root), secrets = FixtureWorkerCredentials()
        let snapshot = AIUsageSnapshot(kind: .openAIAPI, updatedAt: Date(), balances: [.init(currency: "USD", total: Decimal(string: "12.3456")!)])
        let network = FixtureUsageNetwork(values: [.success(snapshot), .failure(AIUsageError.sessionExpired)])
        let engine = AIUsageEngine(cache: cache, credentials: secrets, network: network)
        try engine.configure(.init(kind: .openAIAPI, credential: .init(token: "sess-fixture-secret")))
        let success = try await engine.refresh(.openAIAPI)
        let failed = try await engine.refresh(.openAIAPI)
        XCTAssertEqual(failed.snapshot, success.snapshot)
        XCTAssertEqual(failed.error, .sessionExpired)
        XCTAssertEqual(try cache.load(.openAIAPI), failed)
        let contents = try String(contentsOf: cache.file(.openAIAPI))
        XCTAssertFalse(contents.contains("sess-fixture-secret"))
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: cache.file(.openAIAPI).path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }
    func testAutomaticLoginVerifiesBalanceBeforeReplacingWorkingAccount() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = AIUsageCache(directory: root), secrets = FixtureWorkerCredentials()
        let old = AIUsageCredential(token: "sess-old-working")
        let initial = AIUsageEngine(cache: cache, credentials: secrets)
        try initial.configure(.init(kind: .openAIAPI, credential: old))
        let before = try Data(contentsOf: cache.file(.openAIAPI))
        let rejected = AIUsageEngine(cache: cache, credentials: secrets, network: FixtureUsageNetwork(values: [.failure(AIUsageError.sessionExpired)]))
        do { _ = try await rejected.connectOpenAI(.init(token: "sess-invalid-new")); XCTFail("Expected failure") } catch {}
        XCTAssertEqual(try secrets.read(.openAIAPI), old)
        XCTAssertEqual(try Data(contentsOf: cache.file(.openAIAPI)), before)
        let snapshot = AIUsageSnapshot(kind: .openAIAPI, updatedAt: Date(), balances: [.init(currency: "USD", total: 42)])
        let accepted = AIUsageEngine(cache: cache, credentials: secrets, network: FixtureUsageNetwork(values: [.success(snapshot)]))
        let fresh = AIUsageCredential(token: "sess-new-verified", organization: "org-selected")
        let record = try await accepted.connectOpenAI(fresh)
        XCTAssertEqual(record.snapshot, snapshot)
        XCTAssertEqual(try secrets.read(.openAIAPI), fresh)
        XCTAssertEqual(try cache.load(.openAIAPI), record)
        XCTAssertFalse(try String(contentsOf: cache.file(.openAIAPI)).contains("sess-"))
    }
    func testMissingCredentialsNeverFetchNetworkOrInventBalance() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let network = FixtureUsageNetwork(values: [])
        let engine = AIUsageEngine(cache: .init(directory: root), credentials: FixtureWorkerCredentials(), network: network)
        let record = try await engine.refresh(.openAIAPI)
        XCTAssertEqual(record.error, .missingSession); XCTAssertNil(record.snapshot)
        let calls = await network.calls; XCTAssertEqual(calls, 0)
    }
    func testCorruptCacheIsPreservedAndDoesNotChangeCredentials() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cache = AIUsageCache(directory: root), secrets = FixtureWorkerCredentials()
        let data = Data("not json".utf8); try data.write(to: cache.file(.openAIAPI))
        let engine = AIUsageEngine(cache: cache, credentials: secrets)
        XCTAssertThrowsError(try engine.configure(.init(kind: .openAIAPI, credential: .init(token: "sess-new"))))
        XCTAssertNil(try secrets.read(.openAIAPI)); XCTAssertEqual(try Data(contentsOf: cache.file(.openAIAPI)), data)
    }
    func testIndependentWorkersCannotReplaceCredentialDuringRequestAndNewAccountClearsOldCache() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = AIUsageCache(directory: root), secrets = FixtureWorkerCredentials(), network = PendingUsageNetwork()
        let engine = AIUsageEngine(cache: cache, credentials: secrets, network: network)
        try engine.configure(.init(kind: .openAIAPI, credential: .init(token: "sess-old")))
        let running = Task { try await engine.refresh(.openAIAPI) }
        await network.waitForRequest()
        let otherWorker = AIUsageEngine(cache: cache, credentials: secrets)
        XCTAssertThrowsError(try otherWorker.configure(.init(kind: .openAIAPI, credential: .init(token: "sess-new")))) { XCTAssertEqual($0 as? AIUsageError, .busy) }
        await network.complete()
        _ = try await running.value
        try otherWorker.configure(.init(kind: .openAIAPI, credential: .init(token: "sess-new")))
        XCTAssertNil(try cache.load(.openAIAPI)?.snapshot)
        try otherWorker.disconnect(.openAIAPI)
        XCTAssertNil(try secrets.read(.openAIAPI)); XCTAssertNil(try cache.load(.openAIAPI)?.credentialRevision)
    }
    func testSubscriptionUsesSameBackgroundTransactionWithoutKeyOrModelCalls() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let engine = AIUsageEngine(cache: .init(directory: root), credentials: FixtureWorkerCredentials(), subscription: {
            Data(#"{"rateLimits":{"planType":"prolite","primary":{"usedPercent":12,"windowDurationMins":10080}}}"#.utf8)
        })
        let record = try await engine.refresh(.subscription)
        XCTAssertEqual(record.snapshot?.plan, "prolite"); XCTAssertNil(record.error)
        XCTAssertEqual(record.snapshot?.windows.first?.remainingPercent, 88)
    }
    private func directory() -> URL { FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("MacoAIUsage-" + UUID().uuidString) }
}

@MainActor
final class AIUsageViewModelTests: XCTestCase {
    func testRefreshQueriesConfiguredProvidersAndRetainsTimestampOnFailure() async {
        let now = Date()
        let snapshot = AIUsageSnapshot(kind: .openAIAPI, updatedAt: now, balances: [.init(currency: "USD", total: 12)])
        let service = FixtureAIUsageService(status: .init(openAIConfigured: true), records: [
            .subscription: [.init(kind: .subscription, attemptedAt: now, snapshot: .init(kind: .subscription, updatedAt: now, plan: "plus"))],
            .openAIAPI: [.init(kind: .openAIAPI, attemptedAt: now, snapshot: snapshot), .init(kind: .openAIAPI, attemptedAt: now.addingTimeInterval(1), snapshot: snapshot, error: .sessionExpired)]])
        let model = AIUsageViewModel(service: service, cache: FixtureUsageCache())
        await model.refresh(); await model.refresh()
        let calls = await service.calls; XCTAssertEqual(calls.filter { $0 == .openAIAPI }.count, 1); XCTAssertFalse(calls.contains(.deepSeek))
        await model.refresh(force: true)
        XCTAssertEqual(model.snapshots[.openAIAPI]?.updatedAt, now)
        XCTAssertTrue(model.cached.contains(.openAIAPI)); XCTAssertNotNil(model.errors[.openAIAPI])
    }
    func testBackgroundUpdatesAppearWithoutAnotherNetworkRequestAndManualRecordsAreNotDisplayed() async {
        let cache = FixtureUsageCache(), now = Date()
        cache.records[.openAIAPI] = .init(kind: .openAIAPI, attemptedAt: now, snapshot: .init(kind: .openAIAPI, updatedAt: now, balances: [.init(currency: "USD", total: 999)], manual: true))
        let model = AIUsageViewModel(service: FixtureAIUsageService(), cache: cache)
        XCTAssertNil(model.snapshots[.openAIAPI])
        // A new view reads the exact persisted worker timestamp, not a recomputed allowance.
        cache.records[.openAIAPI] = .init(kind: .openAIAPI, attemptedAt: now.addingTimeInterval(1), snapshot: .init(kind: .openAIAPI, updatedAt: now, balances: [.init(currency: "USD", total: 7)]))
        let reopened = AIUsageViewModel(service: FixtureAIUsageService(), cache: cache)
        XCTAssertEqual(reopened.snapshots[.openAIAPI]?.balances.first?.total, 7)
        XCTAssertTrue(reopened.cached.contains(.openAIAPI))
    }
    func testFailedCredentialSaveDoesNotClearExistingAccount() async throws {
        let service = FixtureAIUsageService(status: .init(openAIConfigured: true)); await service.failWrites()
        let cache = FixtureUsageCache(), now = Date()
        cache.records[.openAIAPI] = .init(kind: .openAIAPI, attemptedAt: now, snapshot: .init(kind: .openAIAPI, updatedAt: now, balances: [.init(currency: "USD", total: 8)]), credentialRevision: "existing")
        let model = AIUsageViewModel(service: service, cache: cache)
        do { try await model.configure(.openAIAPI, token: "sess-new"); XCTFail("Expected error") } catch {}
        XCTAssertEqual(model.snapshots[.openAIAPI]?.balances.first?.total, 8); XCTAssertTrue(model.hasOpenAISession)
    }
}

private final class FixtureWorkerCredentials: AIUsageCredentialStoring {
    var values: [AIUsageKind: AIUsageCredential] = [:]
    func read(_ kind: AIUsageKind) throws -> AIUsageCredential? { values[kind] }
    func write(_ credential: AIUsageCredential?, for kind: AIUsageKind) throws { values[kind] = credential }
}
private actor FixtureUsageNetwork: AIUsageNetworking {
    var values: [Result<AIUsageSnapshot, Error>], calls = 0
    init(values: [Result<AIUsageSnapshot, Error>]) { self.values = values }
    func fetch(_ kind: AIUsageKind, credential: AIUsageCredential) async throws -> AIUsageSnapshot {
        calls += 1; return try values.removeFirst().get()
    }
}
private actor PendingUsageNetwork: AIUsageNetworking {
    var started = false
    var waiter: CheckedContinuation<Void, Never>?
    var pending: CheckedContinuation<AIUsageSnapshot, Never>?
    func fetch(_ kind: AIUsageKind, credential: AIUsageCredential) async throws -> AIUsageSnapshot {
        await withCheckedContinuation { pending = $0; started = true; waiter?.resume(); waiter = nil }
    }
    func waitForRequest() async { if !started { await withCheckedContinuation { waiter = $0 } } }
    func complete() { pending?.resume(returning: .init(kind: .openAIAPI, updatedAt: Date(), balances: [.init(currency: "USD", total: 15)])); pending = nil }
}
private final class FixtureUsageCache: AIUsageCacheReading {
    var records: [AIUsageKind: AIUsageRecord] = [:]
    func loadRecords() throws -> [AIUsageKind: AIUsageRecord] { records }
}
private actor FixtureAIUsageService: AIUsageServing {
    var status: AIUsageCredentialStatus
    var records: [AIUsageKind: [AIUsageRecord]], calls: [AIUsageKind] = [], writeFails = false
    init(status: AIUsageCredentialStatus = .init(), records: [AIUsageKind: [AIUsageRecord]] = [:]) { self.status = status; self.records = records }
    func refresh(_ kind: AIUsageKind) async throws -> AIUsageRecord {
        calls.append(kind)
        guard var values = records[kind], !values.isEmpty else { throw AIUsageError.network }
        let value = values.removeFirst(); records[kind] = values; return value
    }
    func credentialStatus() async throws -> AIUsageCredentialStatus { status }
    func connectOpenAI(_ credential: AIUsageCredential) async throws -> AIUsageRecord { throw AIUsageError.network }
    func configure(_ kind: AIUsageKind, token: String, organization: String?) async throws { if writeFails { throw AIUsageError.keychain } }
    func disconnect(_ kind: AIUsageKind) async throws {}
    func failWrites() { writeFails = true }
}

final class OpenAISessionCaptureTests: XCTestCase {
    func testNavigationAllowsVerificationFramesAndHTTPSIdentityProvidersButNotUnsafeTopLevelURLs() {
        for raw in ["https://platform.openai.com", "https://accounts.google.com", "https://appleid.apple.com"] {
            XCTAssertTrue(OpenAISessionCapture.allowsNavigation(URL(string: raw), mainFrame: true, popup: false))
        }
        for raw in ["about:blank", "data:text/html,verification", "blob:https://challenges.cloudflare.com/fixture"] {
            XCTAssertTrue(OpenAISessionCapture.allowsNavigation(URL(string: raw), mainFrame: false, popup: false))
            XCTAssertFalse(OpenAISessionCapture.allowsNavigation(URL(string: raw), mainFrame: true, popup: false))
        }
        XCTAssertTrue(OpenAISessionCapture.allowsNavigation(URL(string: "about:blank"), mainFrame: true, popup: true))
        for raw in ["file:///etc/passwd", "http://auth.openai.com", "maco://open", "https://password@evil.example"] {
            XCTAssertFalse(OpenAISessionCapture.allowsNavigation(URL(string: raw), mainFrame: true, popup: false))
        }
    }

    func testBridgeAcceptsOnlyOfficialMainFrameBalanceSessionAndSelectedOrganization() throws {
        let body = ["url": OpenAISessionCapture.balanceURL, "token": "sess-fixture", "organization": "org-selected"]
        let frame = URL(string: "https://platform.openai.com/settings/organization/billing/overview")!
        let value = OpenAISessionCapture.credential(body: body, frameURL: frame, originScheme: "https", originHost: "platform.openai.com", originPort: 443, mainFrame: true)
        XCTAssertEqual(value?.token, "sess-fixture"); XCTAssertEqual(value?.organization, "org-selected")
        for (scheme, host, port, main) in [("https", "evil.example", 443, true), ("http", "platform.openai.com", 80, true), ("https", "platform.openai.com.evil.example", 443, true), ("https", "platform.openai.com", 443, false), ("https", "platform.openai.com", 444, true)] {
            XCTAssertNil(OpenAISessionCapture.credential(body: body, frameURL: frame, originScheme: scheme, originHost: host, originPort: port, mainFrame: main))
        }
        XCTAssertNil(OpenAISessionCapture.credential(body: body, frameURL: URL(string: "https://evil.example"), originScheme: "https", originHost: "platform.openai.com", originPort: 443, mainFrame: true))
        for bad in [["url": OpenAISessionCapture.balanceURL, "token": "sk-proj-not-session"], ["url": "https://evil.example/credit_grants", "token": "sess-fixture"], ["url": OpenAISessionCapture.balanceURL, "token": "sess-fixture", "organization": "org-x\r\nInjected: header"]] {
            XCTAssertNil(OpenAISessionCapture.credential(body: bad, frameURL: frame, originScheme: "https", originHost: "platform.openai.com", originPort: 443, mainFrame: true))
        }
    }

    func testCaptureScriptObservesFetchAndXHRWithoutReadingLoginBodiesOrUnrelatedHeaders() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript(Self.fixture)
        context.evaluateScript(OpenAISessionCapture.script(handler: "captureTest"))
        XCTAssertNil(context.exception)
        context.evaluateScript(#"""
        const endpoint = 'https://api.openai.com/v1/dashboard/billing/credit_grants';
        const response = fetch(endpoint, {headers: {Authorization:'Bearer sess-fetch-fixture', 'OpenAI-Organization':'org-one'}});
        var forwarded = response === lastResponse;
        fetch('https://auth.openai.com/login', {method:'POST', body:'password=must-not-read', get headers() { throw new Error('unrelated headers inspected'); }});
        nextStatus = 401; fetch(endpoint, {headers:{Authorization:'Bearer sess-expired'}}); nextStatus = 200;
        fetch('https://api.openai.com/v1/responses', {headers:{Authorization:'Bearer sess-unrelated'}});
        const xhr = new XMLHttpRequest(); xhr.open('GET', endpoint); xhr.setRequestHeader('authorization', 'Bearer sess-xhr-fixture'); xhr.setRequestHeader('OpenAI-Organization', 'org-two'); xhr.send();
        const login = new XMLHttpRequest(); login.open('POST', 'https://auth.openai.com/login'); login.send('password=must-not-read');
        """#)
        XCTAssertNil(context.exception)
        XCTAssertTrue(context.evaluateScript("forwarded")!.toBool())
        let text = try XCTUnwrap(context.evaluateScript("JSON.stringify(messages)")?.toString())
        let messages = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: String]])
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages.map { $0["token"]! }, ["sess-fetch-fixture", "sess-xhr-fixture"])
        XCTAssertEqual(messages.map { $0["organization"]! }, ["org-one", "org-two"])
        XCTAssertFalse(text.contains("password")); XCTAssertFalse(text.contains("expired"))
    }

    private static let fixture = #"""
    var window = this, location = {origin:'https://platform.openai.com', href:'https://platform.openai.com/'};
    window.top = window;
    class URL { constructor(raw) { this.href = String(raw); } toString() { return this.href; } }
    class Headers {
      constructor(input) { this.fields = {}; if (input instanceof Headers) this.fields = {...input.fields}; else if (input) for (const [k,v] of Object.entries(input)) this.fields[k.toLowerCase()] = v; }
      get(key) { return this.fields[key.toLowerCase()] || null; }
      append(key, value) { this.fields[key.toLowerCase()] = value; }
    }
    var messages = [], lastResponse = null, nextStatus = 200;
    window.webkit = {messageHandlers:{captureTest:{postMessage: value => messages.push(value)}}};
    window.fetch = function(input) { const response = {status:nextStatus, url:typeof input === 'string' ? input : input.url}; lastResponse = response; return {then: callback => callback(response)}; };
    class XMLHttpRequest {
      constructor() { this.listeners = []; this.status = 200; }
      open(method, url) { this.responseURL = url; }
      setRequestHeader() {}
      addEventListener(name, callback) { this.listeners.push(callback); }
      send() { this.listeners.forEach(callback => callback()); }
    }
    """#
}

@MainActor
final class OpenAILoginViewModelTests: XCTestCase {
    func testLoginCompletesOnlyAfterVerifiedConnection() async {
        var calls = 0, completed = false
        let model = OpenAILoginViewModel { _ in calls += 1 }
        model.onConnected = { completed = true }
        model.accept(.init(token: "sess-fixture"))
        model.accept(.init(token: "sess-fixture"))
        for _ in 0..<100 where !completed { await Task.yield() }
        XCTAssertEqual(calls, 1); XCTAssertTrue(completed); XCTAssertTrue(model.completed); XCTAssertFalse(model.connecting)
    }
    func testFailedLoginDoesNotReportSuccessAndClosedWindowIgnoresCandidates() async {
        var completed = false
        let model = OpenAILoginViewModel { _ in throw AIUsageError.sessionExpired }
        model.onConnected = { completed = true }
        model.accept(.init(token: "sess-fixture"))
        for _ in 0..<100 where model.connecting { await Task.yield() }
        XCTAssertFalse(completed); XCTAssertFalse(model.completed); XCTAssertNotNil(model.error)
        model.close()
        model.accept(.init(token: "sess-new"))
        XCTAssertFalse(model.connecting)
    }
}

final class BrowserStorageReaderTests: XCTestCase {
    func testNativeReaderUsesLatestLiveValuesAndNeverChangesSourceOrExportsOtherSites() throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "OpenAIBrowserLevelDB", withExtension: nil))
        let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/XPCServices/MacoAIUsageHelper.xpc/Contents/Resources/BrowserStorageReader")
        let before = try inventory(fixture)
        let value = try ChromiumStorageReader(executable: executable).read(source: fixture)
        XCTAssertEqual(value.entries["session"], "sess-current-fixture")
        XCTAssertNil(value.entries["deleted"]); XCTAssertNil(value.entries["private"])
        XCTAssertEqual(value.entries["latin"], "café")
        XCTAssertEqual(value.entries["unicode"], "中文 😀")
        XCTAssertEqual(value.entries["compressed"]?.count, 40000)
        XCTAssertEqual(try inventory(fixture), before)
    }
    func testUnsupportedDatabaseAndOversizedPayloadFailBeforeImport() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("../../outside\n".utf8).write(to: root.appendingPathComponent("CURRENT"))
        let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/XPCServices/MacoAIUsageHelper.xpc/Contents/Resources/BrowserStorageReader")
        XCTAssertThrowsError(try ChromiumStorageReader(executable: executable).read(source: root))
        XCTAssertThrowsError(try OpenAIBrowserStorage(origin: "https://unrelated.example", entries: ["token": "fixture"]).validate())
        XCTAssertThrowsError(try OpenAIBrowserStorage(origin: "https://platform.openai.com", entries: [:]).validate())
        XCTAssertThrowsError(try OpenAIBrowserStorage(origin: "https://platform.openai.com", entries: ["token": String(repeating: "x", count: 2*1024*1024)]).validate())
    }
    func testProfileDiscoveryDoesNotAcceptArbitraryPathsAndRequiresClosedBrowser() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = root.appendingPathComponent("Library/Application Support/Google/Chrome/Profile 2/Local Storage/leveldb")
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try Data("MANIFEST-000001\n".utf8).write(to: storage.appendingPathComponent("CURRENT"))
        XCTAssertEqual(BrowserProfileDiscovery.profiles(home: root, running: []).map(\.id), ["chrome:Profile 2"])
        XCTAssertEqual(try BrowserProfileDiscovery.source("chrome:Profile 2", home: root, running: []).path, storage.path)
        XCTAssertThrowsError(try BrowserProfileDiscovery.source("chrome:Profile 2", home: root, running: ["com.google.Chrome"])) { XCTAssertEqual($0 as? BrowserStorageError, .running) }
        for id in ["chrome:../Default", "unknown:Default", "chrome:/tmp", "chrome:Profile 2/Local Storage"] {
            XCTAssertThrowsError(try BrowserProfileDiscovery.source(id, home: root, running: []))
        }
    }
    private func inventory(_ directory: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) { result[file.lastPathComponent] = try Data(contentsOf: file) }
        return result
    }
}

final class OpenAIBrowserStorageScriptTests: XCTestCase {
    func testImportRestoresExactUnicodeValuesAndDoesNotOverwriteRefreshedStateOnNextNavigation() throws {
        let context = try context()
        let payload = OpenAIBrowserStorage(origin: "https://platform.openai.com", entries: ["session":"sess-synthetic", "unicode":"中文 😀", "__proto__":"stored-as-string"])
        let script = try OpenAIBrowserStorageScript.source(payload, id: "fixture-once", handler: "importTest")
        context.evaluateScript(script); XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("localStorage.getItem('unicode')")?.toString(), "中文 😀")
        XCTAssertEqual(context.evaluateScript("localStorage.getItem('__proto__')")?.toString(), "stored-as-string")
        XCTAssertTrue(context.evaluateScript("({}).polluted === undefined")!.toBool())
        context.evaluateScript("localStorage.setItem('session','refreshed-after-login')")
        context.evaluateScript(script)
        XCTAssertEqual(context.evaluateScript("localStorage.getItem('session')")?.toString(), "refreshed-after-login")
        XCTAssertTrue(context.evaluateScript("messages[0].ok")!.toBool())
    }
    func testStorageWriteFailureRestoresPreviousMacoValues() throws {
        let context = try context()
        context.evaluateScript("localStorage.setItem('old','keep'); failOnce = 'new-failure'")
        let payload = OpenAIBrowserStorage(origin: "https://platform.openai.com", entries: ["new-failure":"fixture", "another":"value"])
        context.evaluateScript(try OpenAIBrowserStorageScript.source(payload, id: "fixture-fail", handler: "importTest"))
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("localStorage.getItem('old')")?.toString(), "keep")
        XCTAssertEqual(context.evaluateScript("localStorage.length")?.toInt32(), 1)
        XCTAssertFalse(context.evaluateScript("messages[0].ok")!.toBool())
        XCTAssertTrue(context.evaluateScript("messages[0].restored")!.toBool())
    }
    func testImportDoesNotRunOnOtherOriginsOrSubframes() throws {
        let context = try context()
        context.evaluateScript("location.origin='https://unrelated.example'; localStorage.setItem('old','keep')")
        let payload = OpenAIBrowserStorage(origin: "https://platform.openai.com", entries: ["session":"fixture"])
        let script = try OpenAIBrowserStorageScript.source(payload, id: "fixture", handler: "importTest")
        context.evaluateScript(script)
        XCTAssertEqual(context.evaluateScript("localStorage.getItem('old')")?.toString(), "keep")
        context.evaluateScript("location.origin='https://platform.openai.com'; window.top={}")
        context.evaluateScript(script)
        XCTAssertEqual(context.evaluateScript("messages.length")?.toInt32(), 0)
    }
    private func context() throws -> JSContext {
        let context = try XCTUnwrap(JSContext())
        let atob: @convention(block) (String) -> String = { text in String(data: Data(base64Encoded: text) ?? Data(), encoding: .isoLatin1) ?? "" }
        let utf8: @convention(block) (JSValue) -> String = { value in
            let numbers = value.toArray() as? [NSNumber] ?? []
            return String(bytes: numbers.map(\.uint8Value), encoding: .utf8) ?? ""
        }
        context.setObject(atob, forKeyedSubscript: "atob" as NSString)
        context.setObject(utf8, forKeyedSubscript: "fixtureUTF8" as NSString)
        context.evaluateScript(#"""
        var window=this, location={origin:'https://platform.openai.com'}, messages=[], failOnce=''; window.top=window;
        class TextDecoder { decode(bytes) { return fixtureUTF8(Array.from(bytes)); } }
        class Storage {
          constructor() { this.data=new Map(); }
          get length() { return this.data.size; }
          key(i) { return Array.from(this.data.keys())[i]; }
          getItem(key) { return this.data.has(key) ? this.data.get(key) : null; }
          setItem(key,value) { if (key === failOnce) { failOnce=''; throw new Error('fixture quota failure'); } this.data.set(key,value); }
          clear() { this.data.clear(); }
        }
        var localStorage=new Storage(), sessionStorage=new Storage();
        window.webkit={messageHandlers:{importTest:{postMessage: value => messages.push(value)}}};
        """#)
        return context
    }
}

@MainActor
final class BrowserLoginImportViewModelTests: XCTestCase {
    func testRunningBrowserIsNotReadAndClosedBrowserRequiresExplicitImport() async throws {
        let service = FixtureBrowserImportService()
        let model = BrowserLoginImportViewModel(service: service)
        await model.reload()
        let initialReads = await service.readCount(); XCTAssertEqual(initialReads, 0)
        var applied = false
        let blocked = await model.performImport { _ in applied = true }; XCTAssertFalse(blocked)
        XCTAssertFalse(applied)
        await service.closeBrowser()
        await model.reload()
        let succeeded = await model.performImport { _ in applied = true }; XCTAssertTrue(succeeded)
        XCTAssertTrue(applied)
        let finalReads = await service.readCount(); XCTAssertEqual(finalReads, 1)
    }
}
private actor FixtureBrowserImportService: BrowserLoginImportServing {
    private var running = true, reads = 0
    func profiles() async throws -> [BrowserStorageProfile] { [.init(browser: .chrome, directory: "Default", running: running)] }
    func read(_ id: String) async throws -> OpenAIBrowserStorage { reads += 1; return .init(origin: "https://platform.openai.com", entries: ["session":"synthetic-fixture"]) }
    func closeBrowser() { running = false }
    func readCount() -> Int { reads }
}
