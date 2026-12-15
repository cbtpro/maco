import AppKit
import Combine
import Foundation
import ServiceManagement

@MainActor
final class WebManagementViewModel: ObservableObject {
    @Published private(set) var status: WebServiceStatus?
    @Published private(set) var busy = false
    @Published var error: String?
    private var refreshInFlight = false
    private var agent: SMAppService { .agent(plistName: "com.chenbitao.maco.background-agent.plist") }
    func refresh() async {
        #if MACO_TEST_HOST
        return
        #else
        guard !refreshInFlight, !busy else { return }
        guard agent.status == .enabled else { status = nil; return }
        refreshInFlight = true; defer { refreshInFlight = false }
        do {
            let response: (Data?, String?) = try await BackgroundServiceClient.agent { proxy, finish in proxy.webServiceStatus { finish(($0, $1)) } }
            status = try BackgroundServiceClient.decode(response, as: WebServiceStatus.self)
        } catch { self.error = error.localizedDescription }
        #endif
    }
    func configure(enabled: Bool, allowLAN: Bool) async {
        guard !busy else { return }; busy = true; defer { busy = false }
        #if !MACO_TEST_HOST
        do {
            if agent.status != .enabled { try agent.register() }
            guard agent.status == .enabled else { throw BackgroundServiceError(message: "请在系统设置的登录项中允许 Maco 后台服务，然后重试。") }
            let error: String? = try await BackgroundServiceClient.agent { proxy, finish in proxy.configureWebService(enabled, allowLAN: allowLAN, reply: finish) }
            if let error { throw BackgroundServiceError(message: error) }
            self.error = nil
            let response: (Data?, String?) = try await BackgroundServiceClient.agent { proxy, finish in proxy.webServiceStatus { finish(($0, $1)) } }
            status = try BackgroundServiceClient.decode(response, as: WebServiceStatus.self)
        } catch { self.error = error.localizedDescription }
        #endif
    }
    func open() async {
        guard !busy else { return }; busy = true; defer { busy = false }
        #if !MACO_TEST_HOST
        do {
            let response: (Data?, String?) = try await BackgroundServiceClient.agent { proxy, finish in proxy.openWebManagement { finish(($0, $1)) } }
            let issued = try BackgroundServiceClient.decode(response, as: WebIssuedToken.self)
            guard let url = URL(string: "http://127.0.0.1:\(WebHTTPServer.port)/#token=" + issued.token) else { throw WebManagementFailure.invalid }
            NSWorkspace.shared.open(url); error = nil
        } catch { self.error = error.localizedDescription }
        #endif
    }
    func observe() async {
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
        }
    }
}
