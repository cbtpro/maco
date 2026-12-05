import SwiftUI
import Foundation
import Network
import UserNotifications
import UniformTypeIdentifiers
import ServiceManagement

// MARK: - Models

enum TargetType: String, Codable, CaseIterable {
    case host = "host"
    case http = "http"
    case dns = "dns"
    case tcp = "tcp"

    var label: String {
        switch self {
        case .host: return L10n.tr("主机")
        case .http: return "HTTP"
        case .dns:  return "DNS"
        case .tcp:  return "TCP"
        }
    }
}

struct MonitorTarget: Identifiable, Codable, Hashable, Transferable {
    var id = UUID()
    var name: String
    var address: String
    var type: TargetType = .host
    var isEnabled: Bool = true
    var isOnline: Bool? = nil
    var latencyMs: Double? = nil
    var lastChecked: Date? = nil

    // Per-target config overrides (nil = use global setting)
    var checkIntervalOverride: TimeInterval? = nil
    var highLatencyThresholdOverrideMs: Double? = nil
    var notificationThrottleOverrideSec: TimeInterval? = nil
    var messageTemplateOverride: String? = nil

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .data)
    }
}

struct CheckResult: Identifiable {
    let id = UUID()
    let targetId: UUID
    let targetName: String
    let isOnline: Bool
    let latencyMs: Double?
    let timestamp: Date
}

struct AppEvent: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let timestamp: Date
    let icon: String
    let color: EventColor

    enum EventColor: String {
        case green, red, yellow, blue
    }
}

enum NetworkStatus {
    case online, offline, noWiFi, noEthernet, noNetwork, checking

    var label: String {
        switch self {
        case .online:      return L10n.tr("网络路径可用")
        case .offline:     return L10n.tr("已断开")
        case .noWiFi:      return L10n.tr("WiFi 未连接")
        case .noEthernet:  return L10n.tr("有线网络未连接")
        case .noNetwork:   return L10n.tr("未检测到网络")
        case .checking:    return L10n.tr("检测中")
        }
    }

    var icon: String {
        switch self {
        case .online:      return "wifi"
        case .offline:     return "wifi.slash"
        case .noWiFi:      return "wifi.exclamationmark"
        case .noEthernet:  return "cable.connector.slash"
        case .noNetwork:   return "antenna.radiowaves.left.and.right.slash"
        case .checking:    return "wifi.exclamationmark"
        }
    }

    var colorName: String {
        switch self {
        case .online:      return "green"
        case .offline:     return "red"
        case .noWiFi:      return "yellow"
        case .noEthernet:  return "yellow"
        case .noNetwork:   return "gray"
        case .checking:    return "yellow"
        }
    }
}

// MARK: - Alert Rule

struct AlertRule: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var targetId: UUID? = nil          // nil = applies to all targets
    var consecutiveFailures: Int = 3   // alert after N consecutive failures
    var latencyWarningMs: Double? = nil
    var latencyCriticalMs: Double? = nil
    var isEnabled: Bool = true
}

// MARK: - Webhook

enum WebhookType: String, Codable, CaseIterable {
    case dingtalk = "dingtalk"
    case feishu = "feishu"
    case wechatWork = "wechat_work"

    var label: String {
        switch self {
        case .dingtalk:     return L10n.tr("钉钉")
        case .feishu:       return L10n.tr("飞书")
        case .wechatWork:   return L10n.tr("企业微信")
        }
    }
}

struct WebhookConfig: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var type: WebhookType
    var url: String
    var isEnabled: Bool = true
}

// MARK: - Monitoring Profile

struct MonitoringProfile: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var targets: [MonitorTarget] = []
    var checkInterval: TimeInterval = 30
    var highLatencyThresholdMs: Double = 200
    var alertRules: [AlertRule] = []
}

// NWConnection delivers callbacks on its configured serial queue.
private final class ProbeState: @unchecked Sendable {
    var finished = false
    var response = Data()
}

private final class PingCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let continuation: CheckedContinuation<Double?, Never>

    init(_ continuation: CheckedContinuation<Double?, Never>) {
        self.continuation = continuation
    }

    func finish(_ result: Double?) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        continuation.resume(returning: result)
    }
}

// MARK: - Chart Time Range

enum ChartTimeRange: String, CaseIterable {
    case fifteenMin = "15分钟"
    case oneHour = "1小时"
    case sixHours = "6小时"
    case oneDay = "24小时"
    case all = "全部"

    var label: String { L10n.tr(rawValue) }

    var seconds: TimeInterval? {
        switch self {
        case .fifteenMin: return 15 * 60
        case .oneHour:    return 3600
        case .sixHours:   return 6 * 3600
        case .oneDay:     return 86400
        case .all:        return nil
        }
    }
}

// MARK: - MonitorStore

@MainActor
final class MonitorStore: ObservableObject {
    static let shared: MonitorStore = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
            return PreviewFixtures.network()
        }
        #endif
        return MonitorStore()
    }()

    // Persisted settings
    @Published var targets: [MonitorTarget] = []
    @Published var checkInterval: TimeInterval = 30
    @Published var isMonitoringEnabled: Bool = false
    @Published private(set) var isMonitoringActive: Bool = false
    @Published var highLatencyThresholdMs: Double = 200
    @Published var notificationThrottleSec: TimeInterval = 60
    @Published var launchAtLoginEnabled: Bool = false

    // Alert rules
    @Published var alertRules: [AlertRule] = []

    // Webhook
    @Published var webhooks: [WebhookConfig] = []

    // Message template
    @Published var messageTemplate: String = MonitorStore.defaultTemplate

    static let defaultTemplate = L10n.tr("【{{状态}}】{{目标名称}}\n地址: {{目标地址}}\n延迟: {{延迟}} | 时间: {{时间}}")

    // Profiles
    @Published var profiles: [MonitoringProfile] = []
    @Published var activeProfileId: UUID?

    // Live state
    @Published var networkStatus: NetworkStatus = .checking
    @Published var currentLatencyMs: Double? = nil
    @Published var checkResults: [CheckResult] = []
    @Published var events: [AppEvent] = []
    @Published var isChecking = false

    // Defaults
    private let defaultGateway = "223.5.5.5"

    // Internal
    private let networkMonitor = NetworkMonitor()
    private var checkTimer: Timer?
    private var lastNotificationTime: Date = .distantPast
    private var targetNotificationTimes: [UUID: Date] = [:]
    private let maxEvents = 100
    private let maxResults = 500

    // Alert tracking
    private var consecutiveFailureCounts: [UUID: Int] = [:]

    private let defaults: UserDefaults
    private let notificationsEnabled: Bool
    private let systemIntegrationEnabled: Bool
    private let pingOverride: ((String, Int, Int) async -> Double?)?
    private let targetProbeOverride: ((MonitorTarget) async -> (online: Bool, latency: Double?))?
    private var checkGeneration = 0
    private enum Keys {
        static let targets = "monitor_targets"
        static let interval = "monitor_check_interval"
        static let enabled = "monitor_enabled"
        static let threshold = "monitor_latency_threshold"
        static let throttle = "monitor_notification_throttle"
        static let launchAtLogin = "monitor_launch_at_login"
        static let alertRules = "monitor_alert_rules"
        static let webhooks = "monitor_webhooks"
        static let messageTemplate = "monitor_message_template"
        static let profiles = "monitor_profiles"
        static let activeProfileId = "monitor_active_profile_id"
    }

    init(
        defaults: UserDefaults = .standard,
        startServices: Bool = true,
        notificationsEnabled: Bool = true,
        systemIntegrationEnabled: Bool = true,
        pingOverride: ((String, Int, Int) async -> Double?)? = nil,
        targetProbeOverride: ((MonitorTarget) async -> (online: Bool, latency: Double?))? = nil
    ) {
        self.defaults = defaults
        self.notificationsEnabled = notificationsEnabled
        self.systemIntegrationEnabled = systemIntegrationEnabled
        self.pingOverride = pingOverride
        self.targetProbeOverride = targetProbeOverride
        loadSettings()
        if startServices && systemIntegrationEnabled {
            startPathMonitor()
            if isMonitoringEnabled {
                startCheckTimer()
                Task { await runChecks(force: true) }
            }
        }
    }

    // MARK: - Lifecycle

    private func startPathMonitor() {
        networkMonitor.onPathChange = { [weak self] isOnline, interfaceInfo in
            Task { @MainActor in
                self?.handlePathUpdate(isOnline: isOnline, interfaceInfo: interfaceInfo)
            }
        }
        networkMonitor.start()
    }

    func startMonitoring() {
        checkGeneration += 1
        isMonitoringEnabled = true
        saveSettings()
        requestNotificationPermission()
        startCheckTimer()
        Task { await runChecks(force: true) }
    }

    func stopMonitoring() {
        isMonitoringEnabled = false
        checkGeneration += 1
        saveSettings()
        checkTimer?.invalidate()
        checkTimer = nil
        isMonitoringActive = false
    }

    // MARK: - Path Updates

    private func handlePathUpdate(isOnline: Bool, interfaceInfo: NetworkInterfaceInfo) {
        let previous = networkStatus

        if isOnline {
            networkStatus = .online
        } else {
            currentLatencyMs = nil
            if interfaceInfo.hasAnyInterface {
                if interfaceInfo.hasWiFi && interfaceInfo.hasEthernet {
                    networkStatus = .offline
                } else if interfaceInfo.hasWiFi {
                    networkStatus = .noWiFi
                } else {
                    networkStatus = .noEthernet
                }
            } else {
                networkStatus = .noNetwork
            }
        }

        guard previous != .checking else { return }
        guard previous != networkStatus else { return }

        let newStatus = networkStatus
        guard isMonitoringEnabled else { return }

        if newStatus == .online {
            addEvent(title: L10n.tr("网络已恢复"), detail: L10n.tr("网络连接已恢复正常"), icon: "wifi", color: .green)
            notify(title: L10n.tr("网络已恢复"), body: L10n.tr("网络连接已恢复正常"))
            Task { await runChecks() }
        } else if previous == .online {
            let detail: String
            switch newStatus {
            case .noWiFi:      detail = L10n.tr("WiFi 连接已断开")
            case .noEthernet:  detail = L10n.tr("有线网络已断开")
            case .noNetwork:   detail = L10n.tr("未检测到任何网络接口")
            default:           detail = L10n.tr("网络连接已中断")
            }
            addEvent(title: L10n.tr("网络已断开"), detail: detail, icon: newStatus.icon, color: .red)
            notify(title: L10n.tr("网络已断开"), body: detail)
        } else {
            addEvent(title: L10n.tr("网络状态变更"), detail: L10n.format("当前状态：%@", newStatus.label), icon: newStatus.icon, color: .yellow)
        }
    }

    // MARK: - Timer

    private func startCheckTimer() {
        checkTimer?.invalidate()
        checkTimer = nil
        isMonitoringActive = false
        guard isMonitoringEnabled else { return }
        let interval = computeTimerInterval()
        let timer = Timer(
            timeInterval: interval,
            repeats: true
        ) { [weak self] _ in
            Task { [weak self] in await self?.runChecks() }
        }
        RunLoop.main.add(timer, forMode: .common)
        checkTimer = timer
        isMonitoringActive = timer.isValid
    }

    /// Compute the timer interval as the minimum of all enabled targets' effective intervals
    private func computeTimerInterval() -> TimeInterval {
        let enabledTargets = targets.filter { $0.isEnabled }
        guard !enabledTargets.isEmpty else { return checkInterval }

        let minInterval = enabledTargets.compactMap { $0.checkIntervalOverride }.min()
        if let minInterval = minInterval {
            return min(minInterval, checkInterval)
        }
        return checkInterval
    }

    /// Get the effective check interval for a specific target
    func effectiveInterval(for target: MonitorTarget) -> TimeInterval {
        target.checkIntervalOverride ?? checkInterval
    }

    /// Get the effective latency threshold for a specific target
    func effectiveLatencyThreshold(for target: MonitorTarget) -> Double {
        target.highLatencyThresholdOverrideMs ?? highLatencyThresholdMs
    }

    func restartTimer() {
        startCheckTimer()
    }

    // MARK: - Checks

    func runChecks(force: Bool = false) async {
        guard !isChecking else { return }
        isChecking = true
        let generation = checkGeneration
        defer {
            isChecking = false
            if generation != checkGeneration && isMonitoringEnabled {
                Task { await runChecks(force: true) }
            }
        }
        let profileID = activeProfileId

        // Per-target checks
        for target in targets {

            // Skip disabled targets
            guard target.isEnabled else { continue }

            // Respect per-target intervals
            let targetInterval = effectiveInterval(for: target)
            if !force, let lastChecked = target.lastChecked,
               Date().timeIntervalSince(lastChecked) < targetInterval {
                continue
            }

            let result: (online: Bool, latency: Double?)

            if let targetProbeOverride {
                result = await targetProbeOverride(target)
            } else {
                switch target.type {
                case .host:
                    if let latency = await performPing(address: target.address, count: 1, timeout: 3) {
                        result = (true, latency)
                    } else {
                        result = (false, nil)
                    }
                case .http:
                    result = await checkHTTP(address: target.address)
                case .dns:
                    result = await checkDNS(address: target.address)
                case .tcp:
                    result = await checkTCP(address: target.address)
                }
            }

            guard generation == checkGeneration, profileID == activeProfileId else { return }
            guard let index = targets.firstIndex(where: { $0.id == target.id }),
                  targets[index].isEnabled,
                  targets[index].address == target.address,
                  targets[index].type == target.type else { continue }
            targets[index].isOnline = result.online
            targets[index].latencyMs = result.latency
            targets[index].lastChecked = Date()

            let checkResult = CheckResult(
                targetId: target.id,
                targetName: target.name,
                isOnline: result.online,
                latencyMs: result.latency,
                timestamp: Date()
            )
            checkResults.append(checkResult)

            // Track consecutive failures for alert rules
            if !result.online {
                consecutiveFailureCounts[target.id, default: 0] += 1
                addEvent(
                    title: L10n.format("%@ 不可达", target.name),
                    detail: L10n.format("%@ 无法连接", target.address),
                    icon: "xmark.circle",
                    color: .red
                )
                notify(
                    title: L10n.format("%@ 不可达", target.name),
                    body: L10n.format("%@ 无法连接", target.address),
                    target: target
                )
                let msg = renderTemplate(forTarget: target, status: L10n.tr("离线"), latency: nil)
                Task { await sendWebhooks(title: L10n.format("%@ 不可达", target.name), message: msg) }
            } else {
                consecutiveFailureCounts[target.id] = 0
                // Recovery notification when target comes back online
                if let wasOffline = target.isOnline, !wasOffline {
                    let msg = renderTemplate(forTarget: target, status: L10n.tr("在线"), latency: result.latency)
                    Task { await sendWebhooks(title: L10n.format("%@ 已恢复", target.name), message: msg) }
                }
            }

            // Evaluate alert rules
            evaluateAlertRules(for: target, result: result)

            // Per-target high latency check (respects override)
            if let latency = result.latency {
                let threshold = effectiveLatencyThreshold(for: target)
                if latency > threshold {
                    addEvent(
                        title: L10n.format("%@ 延迟过高", target.name),
                        detail: String(format: L10n.tr("当前延迟 %.0fms，超过阈值 %.0fms"), latency, threshold),
                        icon: "exclamationmark.triangle",
                        color: .yellow
                    )
                    notify(
                        title: L10n.format("%@ 延迟过高", target.name),
                        body: String(format: L10n.tr("当前延迟 %.0fms，超过阈值 %.0fms"), latency, threshold),
                        target: target
                    )
                    let msg = renderTemplate(forTarget: target, status: L10n.tr("延迟过高"), latency: latency)
                    Task { await sendWebhooks(title: L10n.format("%@ 延迟过高", target.name), message: msg) }
                }
            }
        }

        // A slow reference ping must not delay the first result for monitored targets.
        let generalLatency = await performPing(address: defaultGateway, count: 1, timeout: 3)
        guard generation == checkGeneration, profileID == activeProfileId else { return }
        currentLatencyMs = generalLatency
        if let latency = generalLatency, latency > highLatencyThresholdMs {
            let detail = String(format: L10n.tr("当前延迟 %.0fms，超过阈值 %.0fms"), latency, highLatencyThresholdMs)
            addEvent(title: L10n.tr("网络延迟过高"), detail: detail, icon: "exclamationmark.triangle", color: .yellow)
            notify(title: L10n.tr("网络延迟过高"), body: detail)
        }

        // Trim old data
        if checkResults.count > maxResults {
            checkResults.removeFirst(checkResults.count - maxResults)
        }

        saveSettings()
    }

    // MARK: - Alert Rule Evaluation

    private func evaluateAlertRules(for target: MonitorTarget, result: (online: Bool, latency: Double?)) {
        for rule in alertRules where rule.isEnabled {
            // Check if rule applies to this target
            if let ruleTargetId = rule.targetId, ruleTargetId != target.id {
                continue
            }

            // Consecutive failure alert
            if rule.consecutiveFailures > 0 && !result.online {
                let count = consecutiveFailureCounts[target.id, default: 0]
                if count == rule.consecutiveFailures {
                    let msg = L10n.format("%@ 连续 %@ 次检测失败", target.name, String(count))
                    addEvent(title: L10n.format("告警: %@", rule.name), detail: msg, icon: "exclamationmark.triangle.fill", color: .red)
                    notify(title: L10n.format("告警: %@", rule.name), body: msg, target: target)
                    Task { await sendWebhooks(title: L10n.format("告警: %@", rule.name), message: msg) }
                }
            }

            // Latency warning
            if let threshold = rule.latencyWarningMs, let latency = result.latency, latency >= threshold {
                let isCritical = rule.latencyCriticalMs.map { latency >= $0 } ?? false
                if !isCritical {
                    let msg = String(format: L10n.tr("%@ 延迟 %.0fms，超过警告阈值 %.0fms"), target.name, latency, threshold)
                    addEvent(title: L10n.format("告警: %@", rule.name), detail: msg, icon: "exclamationmark.triangle", color: .yellow)
                    notify(title: L10n.format("告警: %@", rule.name), body: msg, target: target)
                    Task { await sendWebhooks(title: L10n.format("告警: %@", rule.name), message: msg) }
                }
            }

            // Latency critical
            if let threshold = rule.latencyCriticalMs, let latency = result.latency, latency >= threshold {
                let msg = String(format: L10n.tr("%@ 延迟 %.0fms，超过严重阈值 %.0fms"), target.name, latency, threshold)
                addEvent(title: L10n.format("严重告警: %@", rule.name), detail: msg, icon: "exclamationmark.octagon.fill", color: .red)
                notify(title: L10n.format("严重告警: %@", rule.name), body: msg, target: target)
                Task { await sendWebhooks(title: L10n.format("严重告警: %@", rule.name), message: msg) }
            }
        }
    }

    // MARK: - Ping

    private func performPing(address: String, count: Int, timeout: Int) async -> Double? {
        if let pingOverride {
            return await pingOverride(address, count, timeout)
        }
        return await ping(address: address, count: count, timeout: timeout)
    }

    func ping(address: String, count: Int, timeout: Int) async -> Double? {
        guard systemIntegrationEnabled else { return nil }
        let host = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !host.hasPrefix("-"),
              host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        return await withCheckedContinuation { continuation in
            let completion = PingCompletion(continuation)
            DispatchQueue.global(qos: .userInitiated).async {
                completion.finish(ICMPProbe.ping(host: host, timeout: timeout))
            }
            // DNS resolution can outlive the socket timeout; never block the scheduler.
            DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(max(1, timeout) + 2)) {
                completion.finish(nil)
            }
        }
    }

    // MARK: - HTTP Health Check (NWConnection bypasses ATS)

    func checkHTTP(address: String) async -> (online: Bool, latency: Double?) {
        guard systemIntegrationEnabled else { return (false, nil) }
        let urlStr: String
        if address.hasPrefix("http://") || address.hasPrefix("https://") {
            urlStr = address
        } else {
            urlStr = "https://\(address)"
        }

        guard let components = URLComponents(string: urlStr),
              let host = components.host else {
            return (false, nil)
        }

        let isHTTPS = urlStr.hasPrefix("https://")
        let defaultPort = isHTTPS ? 443 : 80
        guard let port = UInt16(exactly: components.port ?? defaultPort), port > 0,
              let endpointPort = NWEndpoint.Port(rawValue: port) else {
            return (false, nil)
        }

        let connParams: NWParameters = isHTTPS ? .tls : .tcp
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: endpointPort)
        let connection = NWConnection(to: endpoint, using: connParams)

        let start = Date()

        return await withCheckedContinuation { continuation in
            let probe = ProbeState()
            let queue = DispatchQueue(label: "maco.http-probe.\(UUID().uuidString)")

            @Sendable func finish(_ online: Bool) {
                guard !probe.finished else { return }
                probe.finished = true
                connection.cancel()
                let latency = online ? Date().timeIntervalSince(start) * 1000 : nil
                continuation.resume(returning: (online, latency))
            }

            @Sendable func receiveResponse() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { content, _, complete, error in
                    guard !probe.finished else { return }
                    if let content { probe.response.append(content) }
                    if let response = String(data: probe.response, encoding: .utf8),
                       let end = response.range(of: "\r\n") {
                        let statusLine = response[..<end.lowerBound]
                        finish(statusLine.hasPrefix("HTTP/1.") || statusLine.hasPrefix("HTTP/2"))
                    } else if error != nil || complete || probe.response.count >= 8192 {
                        finish(false)
                    } else {
                        receiveResponse()
                    }
                }
            }

            connection.stateUpdateHandler = { (state: NWConnection.State) in
                switch state {
                case .ready:
                    let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
                    let query = components.percentEncodedQuery.map { "?\($0)" } ?? ""
                    let request = "HEAD \(path)\(query) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n\r\n"
                    let sendData = Data(request.utf8)
                    connection.send(content: sendData, completion: .idempotent)
                    receiveResponse()

                case .failed:
                    finish(false)

                default:
                    break
                }
            }

            connection.start(queue: queue)

            queue.asyncAfter(deadline: .now() + 10) {
                finish(false)
            }
        }
    }

    // MARK: - DNS Check

    private func checkDNS(address: String) async -> (online: Bool, latency: Double?) {
        guard systemIntegrationEnabled else { return (false, nil) }
        let host = address.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return (false, nil) }

        let start = Date()

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo()
                hints.ai_family = AF_UNSPEC
                hints.ai_socktype = SOCK_STREAM

                var result: UnsafeMutablePointer<addrinfo>?
                let status = getaddrinfo(host, nil, &hints, &result)

                let latency = Date().timeIntervalSince(start) * 1000

                if status == 0 {
                    freeaddrinfo(result)
                    continuation.resume(returning: (true, latency))
                } else {
                    continuation.resume(returning: (false, nil))
                }
            }
        }
    }

    // MARK: - TCP Port Check

    func checkTCP(address: String) async -> (online: Bool, latency: Double?) {
        guard systemIntegrationEnabled else { return (false, nil) }
        // Parse "host:port" format
        let parts = address.split(separator: ":")
        guard parts.count == 2, let port = UInt16(parts[1]), port > 0,
              let endpointPort = NWEndpoint.Port(rawValue: port) else {
            return (false, nil)
        }
        let host = String(parts[0])

        let endpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(host),
            port: endpointPort
        )
        let connection = NWConnection(to: endpoint, using: .tcp)

        let start = Date()

        return await withCheckedContinuation { continuation in
            let probe = ProbeState()
            let queue = DispatchQueue(label: "maco.tcp-probe.\(UUID().uuidString)")

            @Sendable func finish(_ online: Bool) {
                guard !probe.finished else { return }
                probe.finished = true
                connection.cancel()
                let latency = online ? Date().timeIntervalSince(start) * 1000 : nil
                continuation.resume(returning: (online, latency))
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(true)
                case .failed:
                    finish(false)
                default:
                    break
                }
            }

            connection.start(queue: queue)

            queue.asyncAfter(deadline: .now() + 10) {
                finish(false)
            }
        }
    }

    // MARK: - Internet Check

    func checkInternet() async -> Bool {
        guard systemIntegrationEnabled else { return false }
        let url = URL(string: "http://captive.apple.com/hotspot-detect.html")!
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let httpResponse = response as? HTTPURLResponse,
               (200...399).contains(httpResponse.statusCode),
               let body = String(data: data, encoding: .utf8),
               body.contains("Success") {
                return true
            }
            return false
        } catch {
            return false
        }
    }

    // MARK: - Events

    private func addEvent(title: String, detail: String, icon: String, color: AppEvent.EventColor) {
        let event = AppEvent(
            title: title,
            detail: detail,
            timestamp: Date(),
            icon: icon,
            color: color
        )
        events.insert(event, at: 0)
        if events.count > maxEvents {
            events.removeLast(events.count - maxEvents)
        }
    }

    // MARK: - Notifications

    private func requestNotificationPermission() {
        guard notificationsEnabled && systemIntegrationEnabled else { return }
        UNUserNotificationCenter.current().requestAuthorization(
            options: [.alert, .sound]
        ) { _, _ in }
    }

    private func notify(title: String, body: String, target: MonitorTarget? = nil) {
        guard notificationsEnabled && systemIntegrationEnabled else { return }
        let now = Date()
        let previous = target.map { targetNotificationTimes[$0.id] ?? .distantPast } ?? lastNotificationTime
        let throttle = target?.notificationThrottleOverrideSec ?? notificationThrottleSec
        guard now.timeIntervalSince(previous) >= throttle else { return }
        if let target {
            targetNotificationTimes[target.id] = now
        } else {
            lastNotificationTime = now
        }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Webhooks

    func sendWebhooks(title: String, message: String) async {
        guard systemIntegrationEnabled else { return }
        for webhook in webhooks where webhook.isEnabled {
            switch webhook.type {
            case .dingtalk:
                await sendDingTalk(url: webhook.url, title: title, message: message)
            case .feishu:
                await sendFeishu(url: webhook.url, title: title, message: message)
            case .wechatWork:
                await sendWechatWork(url: webhook.url, title: title, message: message)
            }
        }
    }

    private func sendDingTalk(url: String, title: String, message: String) async {
        guard let webhookURL = URL(string: url) else { return }

        let text = "【Maco】\(title)\n\(message)"
        let body: [String: Any] = [
            "msgtype": "text",
            "text": ["content": text]
        ]

        await postWebhook(url: webhookURL, body: body)
    }

    private func sendFeishu(url: String, title: String, message: String) async {
        guard let webhookURL = URL(string: url) else { return }

        let text = "【Maco】\(title)\n\(message)"
        let body: [String: Any] = [
            "msg_type": "text",
            "content": ["text": text]
        ]

        await postWebhook(url: webhookURL, body: body)
    }

    private func sendWechatWork(url: String, title: String, message: String) async {
        guard let webhookURL = URL(string: url) else { return }

        let text = "【Maco】\(title)\n\(message)"
        let body: [String: Any] = [
            "msgtype": "text",
            "text": ["content": text]
        ]

        await postWebhook(url: webhookURL, body: body)
    }

    private func postWebhook(url: URL, body: [String: Any]) async {
        guard systemIntegrationEnabled else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 10

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (_, response) = try await URLSession.shared.data(for: request)
            if let httpResponse = response as? HTTPURLResponse,
               !(200...399).contains(httpResponse.statusCode) {
                // Silently fail — webhook delivery issues shouldn't block the app
            }
        } catch {
            // Silently fail
        }
    }

    /// Send a test message to a specific webhook, returns true on success.
    func testWebhook(id: WebhookConfig.ID) async -> Bool {
        guard let webhook = webhooks.first(where: { $0.id == id }),
              URL(string: webhook.url) != nil else { return false }

        return await testWebhookURL(url: webhook.url, type: webhook.type)
    }

    /// Send a test message to an arbitrary URL + type (used in edit sheet before saving).
    func testWebhookURL(url urlString: String, type: WebhookType) async -> Bool {
        guard systemIntegrationEnabled else { return false }
        guard let webhookURL = URL(string: urlString) else { return false }

        let title = L10n.tr("测试通知")
        let message = L10n.tr("这是一条来自 Maco 的测试消息，如果你收到了说明通知渠道配置正确。")

        let body: [String: Any]
        switch type {
        case .dingtalk:
            body = ["msgtype": "text", "text": ["content": "【Maco】\(title)\n\(message)"]]
        case .feishu:
            body = ["msg_type": "text", "content": ["text": "【Maco】\(title)\n\(message)"]]
        case .wechatWork:
            body = ["msgtype": "text", "text": ["content": "【Maco】\(title)\n\(message)"]]
        }

        var request = URLRequest(url: webhookURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 10

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (_, response) = try await URLSession.shared.data(for: request)
            if let httpResponse = response as? HTTPURLResponse,
               (200...399).contains(httpResponse.statusCode) {
                return true
            }
            return false
        } catch {
            return false
        }
    }

    // MARK: - Message Template

    /// Render the message template for a given target, substituting variables.
    /// If the target has a messageTemplateOverride, use that; otherwise use the global template.
    func renderTemplate(forTarget target: MonitorTarget, status: String, latency: Double?) -> String {
        let template = target.messageTemplateOverride ?? messageTemplate
        let latencyStr = latency.map { String(format: "%.0fms", $0) } ?? "--"
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let timeStr = formatter.string(from: Date())

        let variables = [
            "目标名称": target.name, "targetName": target.name,
            "目标地址": target.address, "targetAddress": target.address,
            "状态": status, "status": status,
            "延迟": latencyStr, "latency": latencyStr,
            "时间": timeStr, "time": timeStr
        ]
        guard let pattern = try? NSRegularExpression(pattern: "\\{\\{([^{}]+)\\}\\}") else { return template }
        var rendered = template
        let matches = pattern.matches(in: template, range: NSRange(template.startIndex..., in: template))
        for match in matches.reversed() {
            guard let keyRange = Range(match.range(at: 1), in: template),
                  let value = variables[String(template[keyRange])],
                  let range = Range(match.range, in: rendered) else { continue }
            rendered.replaceSubrange(range, with: value)
        }
        return rendered
    }

    /// Send a template-rendered test message through all enabled webhooks for a target.
    func testTemplate(target: MonitorTarget) async -> Bool {
        let status = target.isOnline ?? false ? L10n.tr("在线") : L10n.tr("离线")
        let message = renderTemplate(forTarget: target, status: status, latency: target.latencyMs)
        let title = L10n.format("【模板测试】%@", target.name)
        var anySuccess = false
        for webhook in webhooks where webhook.isEnabled {
            let ok: Bool
            switch webhook.type {
            case .dingtalk:
                ok = await postTestWebhook(url: webhook.url, body: [
                    "msgtype": "text",
                    "text": ["content": "【Maco】\(title)\n\(message)"]
                ])
            case .feishu:
                ok = await postTestWebhook(url: webhook.url, body: [
                    "msg_type": "text",
                    "content": ["text": "【Maco】\(title)\n\(message)"]
                ])
            case .wechatWork:
                ok = await postTestWebhook(url: webhook.url, body: [
                    "msgtype": "text",
                    "text": ["content": "【Maco】\(title)\n\(message)"]
                ])
            }
            if ok { anySuccess = true }
        }
        return anySuccess
    }

    /// Post a test webhook and return whether it succeeded.
    private func postTestWebhook(url: String, body: [String: Any]) async -> Bool {
        guard systemIntegrationEnabled else { return false }
        guard let webhookURL = URL(string: url) else { return false }
        var request = URLRequest(url: webhookURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 10
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (_, response) = try await URLSession.shared.data(for: request)
            if let httpResponse = response as? HTTPURLResponse,
               (200...399).contains(httpResponse.statusCode) {
                return true
            }
            return false
        } catch {
            return false
        }
    }

    // MARK: - Target CRUD

    func addTarget(name: String, address: String, type: TargetType = .host) {
        let target = MonitorTarget(name: name, address: address, type: type)
        targets.append(target)
        saveSettings()
    }

    func removeTarget(at offsets: IndexSet) {
        targets.remove(atOffsets: offsets)
        saveSettings()
    }

    func updateTarget(_ target: MonitorTarget) {
        if let index = targets.firstIndex(where: { $0.id == target.id }) {
            targets[index] = target
            saveSettings()
        }
    }

    func removeTarget(id: MonitorTarget.ID) {
        targets.removeAll { $0.id == id }
        saveSettings()
    }

    func moveTarget(id: MonitorTarget.ID, to destinationIndex: Int) {
        guard let fromIndex = targets.firstIndex(where: { $0.id == id }) else { return }
        let clampedDest = min(max(destinationIndex, 0), targets.count - 1)
        guard fromIndex != clampedDest else { return }
        let item = targets.remove(at: fromIndex)
        targets.insert(item, at: clampedDest)
        saveSettings()
    }

    func toggleTargetEnabled(id: MonitorTarget.ID) {
        guard let index = targets.firstIndex(where: { $0.id == id }) else { return }
        targets[index].isEnabled.toggle()
        saveSettings()
        if isMonitoringEnabled {
            startCheckTimer()
        }
    }

    // MARK: - Alert Rule CRUD

    func addAlertRule(_ rule: AlertRule) {
        alertRules.append(rule)
        saveSettings()
    }

    func updateAlertRule(_ rule: AlertRule) {
        if let index = alertRules.firstIndex(where: { $0.id == rule.id }) {
            alertRules[index] = rule
            saveSettings()
        }
    }

    func removeAlertRule(id: AlertRule.ID) {
        alertRules.removeAll { $0.id == id }
        saveSettings()
    }

    // MARK: - Webhook CRUD

    func addWebhook(_ webhook: WebhookConfig) {
        webhooks.append(webhook)
        saveSettings()
    }

    func updateWebhook(_ webhook: WebhookConfig) {
        if let index = webhooks.firstIndex(where: { $0.id == webhook.id }) {
            webhooks[index] = webhook
            saveSettings()
        }
    }

    func removeWebhook(id: WebhookConfig.ID) {
        webhooks.removeAll { $0.id == id }
        saveSettings()
    }

    // MARK: - Profiles

    func addProfile(name: String) {
        let profile = MonitoringProfile(name: name)
        profiles.append(profile)
        saveSettings()
    }

    func renameProfile(id: MonitoringProfile.ID, name: String) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].name = name
        saveSettings()
    }

    func deleteProfile(id: MonitoringProfile.ID) {
        guard profiles.count > 1 else { return }
        profiles.removeAll { $0.id == id }
        if activeProfileId == id {
            switchToProfile(profiles.first!.id)
        }
        saveSettings()
    }

    func switchToProfile(_ id: MonitoringProfile.ID) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        checkGeneration += 1
        // Save current state to active profile
        if let currentId = activeProfileId,
           let index = profiles.firstIndex(where: { $0.id == currentId }) {
            profiles[index].targets = targets
            profiles[index].checkInterval = checkInterval
            profiles[index].highLatencyThresholdMs = highLatencyThresholdMs
            profiles[index].alertRules = alertRules
        }

        // Load new profile
        guard let newIndex = profiles.firstIndex(where: { $0.id == id }) else { return }
        let profile = profiles[newIndex]
        targets = profile.targets
        checkInterval = profile.checkInterval
        highLatencyThresholdMs = profile.highLatencyThresholdMs
        alertRules = profile.alertRules
        activeProfileId = id

        // Reset check state
        checkResults.removeAll()
        consecutiveFailureCounts.removeAll()
        for i in targets.indices {
            targets[i].isOnline = nil
            targets[i].latencyMs = nil
        }

        if isMonitoringEnabled {
            restartTimer()
            Task { await runChecks(force: true) }
        }

        saveSettings()
    }

    func saveCurrentProfile() {
        guard let currentId = activeProfileId,
              let index = profiles.firstIndex(where: { $0.id == currentId }) else { return }
        profiles[index].targets = targets
        profiles[index].checkInterval = checkInterval
        profiles[index].highLatencyThresholdMs = highLatencyThresholdMs
        profiles[index].alertRules = alertRules
        saveSettings()
    }

    // MARK: - CSV Export

    func exportCSV() -> String {
        var csv = L10n.tr("时间,目标,状态,延迟(ms)\n")
        for result in checkResults {
            let dateStr = ISO8601DateFormatter().string(from: result.timestamp)
            let status = result.isOnline ? L10n.tr("在线") : L10n.tr("离线")
            let latency = result.latencyMs.map { String(format: "%.1f", $0) } ?? ""
            let escapedName = csvEscape(result.targetName)
            csv += "\(dateStr),\(escapedName),\(status),\(latency)\n"
        }
        return csv
    }

    private func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        return value
    }

    // MARK: - Persistence

    func saveSettings() {
        if let data = try? JSONEncoder().encode(targets) {
            defaults.set(data, forKey: Keys.targets)
        }
        defaults.set(checkInterval, forKey: Keys.interval)
        defaults.set(isMonitoringEnabled, forKey: Keys.enabled)
        defaults.set(highLatencyThresholdMs, forKey: Keys.threshold)
        defaults.set(notificationThrottleSec, forKey: Keys.throttle)
        defaults.set(launchAtLoginEnabled, forKey: Keys.launchAtLogin)

        if let data = try? JSONEncoder().encode(alertRules) {
            defaults.set(data, forKey: Keys.alertRules)
        }
        if let data = try? JSONEncoder().encode(webhooks) {
            defaults.set(data, forKey: Keys.webhooks)
        }
        defaults.set(messageTemplate, forKey: Keys.messageTemplate)
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: Keys.profiles)
        }
        if let id = activeProfileId {
            defaults.set(id.uuidString, forKey: Keys.activeProfileId)
        }
    }

    private func loadSettings() {
        if let data = defaults.data(forKey: Keys.targets),
           let decoded = try? JSONDecoder().decode([MonitorTarget].self, from: data) {
            targets = decoded
        }

        // An intentionally empty target list must remain empty.
        if defaults.data(forKey: Keys.targets) == nil {
            targets = [
                MonitorTarget(name: L10n.tr("百度"), address: "baidu.com", type: .host),
                MonitorTarget(name: L10n.tr("Apple 系统状态"), address: "https://www.apple.com.cn/cn/support/systemstatus/", type: .http),
            ]
        }

        let interval = defaults.double(forKey: Keys.interval)
        checkInterval = interval > 0 ? interval : 30
        isMonitoringEnabled = defaults.bool(forKey: Keys.enabled)
        let threshold = defaults.double(forKey: Keys.threshold)
        highLatencyThresholdMs = threshold > 0 ? threshold : 200
        let throttle = defaults.double(forKey: Keys.throttle)
        notificationThrottleSec = throttle > 0 ? throttle : 60
        launchAtLoginEnabled = systemIntegrationEnabled && SMAppService.mainApp.status == .enabled

        if let data = defaults.data(forKey: Keys.alertRules),
           let decoded = try? JSONDecoder().decode([AlertRule].self, from: data) {
            alertRules = decoded
        }
        if let data = defaults.data(forKey: Keys.webhooks),
           let decoded = try? JSONDecoder().decode([WebhookConfig].self, from: data) {
            webhooks = decoded
        }

        // Load message template
        if let saved = defaults.string(forKey: Keys.messageTemplate), !saved.isEmpty {
            messageTemplate = saved
        }

        // Load profiles — create default if none exist
        if let data = defaults.data(forKey: Keys.profiles),
           let decoded = try? JSONDecoder().decode([MonitoringProfile].self, from: data),
           !decoded.isEmpty {
            profiles = decoded
        } else {
            let defaultProfile = MonitoringProfile(
                name: L10n.tr("默认"),
                targets: targets,
                checkInterval: checkInterval,
                highLatencyThresholdMs: highLatencyThresholdMs,
                alertRules: alertRules
            )
            profiles = [defaultProfile]
        }

        if let idStr = defaults.string(forKey: Keys.activeProfileId),
           let uuid = UUID(uuidString: idStr),
           profiles.contains(where: { $0.id == uuid }) {
            activeProfileId = uuid
        } else {
            activeProfileId = profiles.first?.id
        }
    }

    // MARK: - Launch at Login

    func setLaunchAtLogin(_ enabled: Bool) {
        guard systemIntegrationEnabled else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginEnabled = enabled
            saveSettings()
        } catch {
            launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
        }
    }
}
