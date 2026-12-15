import Foundation
import ServiceManagement

final class WebNativeOperationsHost: NSObject, NSXPCListenerDelegate, WebNativeOperationsXPC {
    static let shared = WebNativeOperationsHost()
    private let listener = NSXPCListener.anonymous()
    private var started = false
    @MainActor func maintainRegistration() async {
        #if !MACO_TEST_HOST
        if !started { listener.delegate = self; listener.resume(); started = true }
        while !Task.isCancelled {
            if SMAppService.agent(plistName: "com.chenbitao.maco.background-agent.plist").status == .enabled {
                do {
                    let _: Bool = try await BackgroundServiceClient.agent { proxy, finish in proxy.registerWebFileOperations(self.listener.endpoint) { finish(true) } }
                } catch { /* Agent may be restarting; no credentials or raw errors are logged. */ }
            }
            do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
        }
        #endif
    }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let parent = Bundle.main.bundleIdentifier,
              let team = Bundle.main.object(forInfoDictionaryKey: "MacoDevelopmentTeam") as? String,
              BackgroundClientIdentity.accepts(connection, parent: parent + ".background-agent", team: team) else { return false }
        connection.exportedInterface = NSXPCInterface(with: WebNativeOperationsXPC.self)
        connection.exportedObject = self; connection.resume(); return true
    }
    func performWebFileOperation(_ data: Data, reply: @escaping (Data?, String?) -> Void) {
        guard data.count <= WebHTTPRequest.maximumBody else { reply(nil, "请求过大。"); return }
        Task { @MainActor in
            do { reply(try await WebFileOperations.shared.perform(SecurityInput.decode(WebFileCommand.self, data: data, allowedKeys: WebFileCommand.allowedFields)), nil) }
            catch { reply(nil, error.localizedDescription) }
        }
    }
}
