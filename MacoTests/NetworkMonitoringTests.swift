import Foundation
import Combine
import Darwin
import Network
import Security
import XCTest
@testable import Maco

@MainActor
final class NetworkMonitoringTests: XCTestCase {
    func testEmptyTargetsStayEmptyAfterReload() {
        let suite = "MacoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = MonitorStore(defaults: defaults, startServices: false)
        XCTAssertFalse(store.isMonitoringEnabled)
        XCTAssertFalse(store.targets.isEmpty)
        store.targets.removeAll()
        store.saveSettings()

        let reloaded = MonitorStore(defaults: defaults, startServices: false)
        XCTAssertTrue(reloaded.targets.isEmpty)
        XCTAssertFalse(reloaded.isMonitoringEnabled)
    }

    func testProfilesPreserveTargetsAndRules() {
        let suite = "MacoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = MonitorStore(defaults: defaults, startServices: false)
        let originalID = store.activeProfileId!
        store.targets = []
        store.addTarget(name: "Local", address: "localhost", type: .dns)
        store.addAlertRule(AlertRule(name: "Offline"))
        store.addProfile(name: "Work")
        let workID = store.profiles.last!.id

        store.switchToProfile(workID)
        XCTAssertTrue(store.targets.isEmpty)
        store.addTarget(name: "Server", address: "example.com:443", type: .tcp)
        store.switchToProfile(originalID)
        XCTAssertEqual(store.targets.map(\.name), ["Local"])
        XCTAssertEqual(store.alertRules.map(\.name), ["Offline"])
        store.switchToProfile(workID)
        XCTAssertEqual(store.targets.map(\.name), ["Server"])
    }

    func testTemplateAndCSV() {
        let suite = "MacoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = MonitorStore(defaults: defaults, startServices: false)
        let target = MonitorTarget(name: "A,\"B\"", address: "example.com", messageTemplateOverride: "{{目标名称}} {{状态}} {{延迟}}")
        XCTAssertEqual(store.renderTemplate(forTarget: target, status: "在线", latency: 42), "A,\"B\" 在线 42ms")
        store.checkResults = [CheckResult(targetId: target.id, targetName: target.name, isOnline: true, latencyMs: 42, timestamp: Date(timeIntervalSince1970: 0))]
        XCTAssertTrue(store.exportCSV().contains("\"A,\"\"B\"\"\"," + L10n.tr("在线") + ",42.0"))
    }

    func testInvalidPortsFailWithoutConnecting() async {
        let suite = "MacoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MonitorStore(defaults: defaults, startServices: false)

        let tcpZero = await store.checkTCP(address: "localhost:0")
        let tcpOverflow = await store.checkTCP(address: "localhost:65536")
        let httpZero = await store.checkHTTP(address: "http://localhost:0")
        XCTAssertFalse(tcpZero.online)
        XCTAssertFalse(tcpOverflow.online)
        XCTAssertFalse(httpZero.online)
    }

    func testLocalhostPing() async {
        let suite = "MacoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MonitorStore(defaults: defaults, startServices: false)
        var diagnostic = ""
        let direct = ICMPProbe.ping(host: "127.0.0.1", timeout: 3) { diagnostic = $0 }
        XCTAssertNotNil(direct, diagnostic)
        let latency = await store.ping(address: "127.0.0.1", count: 1, timeout: 3)
        XCTAssertNotNil(latency, diagnostic)
    }

    func testICMPSocketAvailable() {
        let socketFD = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        XCTAssertGreaterThanOrEqual(socketFD, 0, String(cString: strerror(errno)))
        if socketFD >= 0 { close(socketFD) }
    }

    func testLocalhostIPv6Ping() async {
        let suite = "MacoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MonitorStore(defaults: defaults, startServices: false)
        var diagnostic = ""
        let direct = ICMPProbe.ping(host: "::1", timeout: 3) { diagnostic = $0 }
        XCTAssertNotNil(direct, diagnostic)
        let latency = await store.ping(address: "::1", count: 1, timeout: 3)
        XCTAssertNotNil(latency, diagnostic)
    }

    func testRestoringEnabledMonitoringImmediatelyChecksTargets() async throws {
        let suite = "MacoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var target = MonitorTarget(name: "Test", address: "example.invalid", type: .dns)
        target.lastChecked = Date()
        defaults.set(try JSONEncoder().encode([target]), forKey: "monitor_targets")
        defaults.set(true, forKey: "monitor_enabled")

        let store = MonitorStore(
            defaults: defaults,
            pingOverride: { _, _, _ in nil },
            targetProbeOverride: { _ in (true, 12) }
        )
        defer { store.stopMonitoring() }
        XCTAssertTrue(store.isMonitoringActive)
        let checked = expectation(description: "Previously enabled target is checked on launch")
        let subscription = store.$checkResults.dropFirst().sink { results in
            if !results.isEmpty { checked.fulfill() }
        }
        await fulfillment(of: [checked], timeout: 3)
        withExtendedLifetime(subscription) {}
        XCTAssertEqual(store.targets.first?.isOnline, true)
        XCTAssertEqual(store.targets.first?.latencyMs, 12)
    }

    func testManualCheckDoesNotWaitForRecentCheckInterval() async throws {
        let suite = "MacoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var target = MonitorTarget(name: "Test", address: "example.invalid", type: .dns)
        target.lastChecked = Date()
        defaults.set(try JSONEncoder().encode([target]), forKey: "monitor_targets")
        let store = MonitorStore(
            defaults: defaults,
            startServices: false,
            pingOverride: { _, _, _ in nil },
            targetProbeOverride: { _ in (true, 5) }
        )

        await store.runChecks(force: true)
        XCTAssertEqual(store.checkResults.count, 1)
        XCTAssertEqual(store.targets.first?.latencyMs, 5)
    }

    func testEnabledMonitoringRunsRepeatedChecks() async throws {
        let suite = "MacoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let target = MonitorTarget(name: "Test", address: "example.invalid", type: .dns)
        defaults.set(try JSONEncoder().encode([target]), forKey: "monitor_targets")
        defaults.set(true, forKey: "monitor_enabled")
        defaults.set(0.1, forKey: "monitor_check_interval")
        let store = MonitorStore(
            defaults: defaults,
            pingOverride: { _, _, _ in nil },
            targetProbeOverride: { _ in (true, 5) }
        )
        defer { store.stopMonitoring() }
        let checkedTwice = expectation(description: "Timer checks target again")
        let subscription = store.$checkResults.dropFirst().sink { results in
            if results.count == 2 { checkedTwice.fulfill() }
        }
        await fulfillment(of: [checkedTwice], timeout: 3)
        withExtendedLifetime(subscription) {}
        XCTAssertGreaterThanOrEqual(store.checkResults.count, 2)
    }

    func testSlowReferencePingDoesNotDelayTargetResults() async throws {
        let suite = "MacoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let target = MonitorTarget(name: "Test", address: "example.invalid", type: .dns)
        defaults.set(try JSONEncoder().encode([target]), forKey: "monitor_targets")
        let pingStarted = expectation(description: "Reference ping started")
        var pendingPing: CheckedContinuation<Double?, Never>?
        let store = MonitorStore(
            defaults: defaults,
            startServices: false,
            pingOverride: { _, _, _ in
                await withCheckedContinuation { continuation in
                    pendingPing = continuation
                    pingStarted.fulfill()
                }
            },
            targetProbeOverride: { _ in (true, 7) }
        )

        let check = Task { await store.runChecks(force: true) }
        await fulfillment(of: [pingStarted], timeout: 3)
        XCTAssertEqual(store.checkResults.count, 1)
        XCTAssertEqual(store.targets.first?.latencyMs, 7)
        guard let pendingPing else {
            check.cancel()
            return
        }
        pendingPing.resume(returning: nil)
        await check.value
    }

    func testTCPAndHTTPProbesAgainstLocalServer() async throws {
        if let task = SecTaskCreateFromSelf(nil),
           SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil) as? Bool == true {
            throw XCTSkip("测试服务器需要监听权限；应用沙盒仅允许作为网络客户端。")
        }
        let suite = "MacoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MonitorStore(defaults: defaults, startServices: false)
        let listener = try NWListener(using: .tcp, on: .any)
        defer { listener.cancel() }
        let ready = expectation(description: "Local server ready")
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                guard data != nil else {
                    connection.cancel()
                    return
                }
                connection.send(content: Data("HTTP/1.1 ".utf8), completion: .contentProcessed { _ in
                    connection.send(content: Data("200 OK\r\nContent-Length: 0\r\n\r\n".utf8), completion: .contentProcessed { _ in
                        connection.cancel()
                    })
                })
            }
        }
        listener.start(queue: .global())
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port?.rawValue)

        let tcp = await store.checkTCP(address: "127.0.0.1:\(port)")
        let http = await store.checkHTTP(address: "http://127.0.0.1:\(port)/health?test=1")
        XCTAssertTrue(tcp.online)
        XCTAssertNotNil(tcp.latency)
        XCTAssertTrue(http.online)
        XCTAssertNotNil(http.latency)
    }
}
