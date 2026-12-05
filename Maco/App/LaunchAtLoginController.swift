import AppKit
import Combine
import ServiceManagement

@MainActor
protocol LoginItemManaging {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
    func openSettings()
}

struct SystemLoginItemService: LoginItemManaging {
    private var canUseSystem: Bool {
        #if MACO_TEST_HOST
        return false
        #else
        return ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1"
        #endif
    }
    var status: SMAppService.Status { canUseSystem ? SMAppService.mainApp.status : .notRegistered }
    func register() throws {
        guard canUseSystem else { throw CocoaError(.userCancelled) }
        try SMAppService.mainApp.register()
    }
    func unregister() throws {
        guard canUseSystem else { throw CocoaError(.userCancelled) }
        try SMAppService.mainApp.unregister()
    }
    func openSettings() {
        guard canUseSystem else { return }
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// System registration is authoritative; a saved preference cannot enable a login item.
@MainActor
final class LaunchAtLoginController: ObservableObject {
    static let shared = LaunchAtLoginController()
    @Published private(set) var status: SMAppService.Status
    @Published private(set) var errorMessage: String?
    private let service: LoginItemManaging
    private var activationObserver: AnyCancellable?

    var isRegistered: Bool { status == .enabled || status == .requiresApproval }
    var requiresApproval: Bool { status == .requiresApproval }

    init(service: LoginItemManaging? = nil, observeActivation: Bool = true) {
        let service = service ?? SystemLoginItemService()
        self.service = service
        self.status = service.status
        if observeActivation {
            activationObserver = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refresh() }
        }
    }

    func refresh() { status = service.status }

    func setEnabled(_ enabled: Bool) {
        refresh()
        errorMessage = nil
        guard enabled != isRegistered else { return }
        do {
            if enabled { try service.register() }
            else { try service.unregister() }
            refresh()
            if (enabled && !isRegistered) || (!enabled && isRegistered) {
                errorMessage = L10n.tr("开机启动设置未生效，请重试。")
            }
        } catch {
            refresh()
            errorMessage = L10n.format("无法更改开机启动：%@", error.localizedDescription)
        }
    }

    func openSettings() { service.openSettings() }
}
