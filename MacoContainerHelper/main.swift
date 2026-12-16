import Foundation
import XPC

private final class ContainerService: NSObject, MacoContainerXPC {
    private var directoryGrantLease: SandboxDirectoryLease?
    func authorizeDirectories(_ data: Data, reply: @escaping (String?) -> Void) {
        do { directoryGrantLease = try SandboxDirectoryGrants.install(data); reply(nil) } catch { reply(error.localizedDescription) }
    }
    let worker: ContainerWorker
    init(_ worker: ContainerWorker) { self.worker = worker }
    func containerRequest(_ data: Data, reply: @escaping (Data?, String?) -> Void) {
        guard data.count <= 8192 else { reply(nil, "请求超过上限。"); return }
        xpc_transaction_begin()
        Task {
            defer { xpc_transaction_end() }
            do {
                let directoryLease = try SandboxDirectoryGrants.acquire()
                defer { withExtendedLifetime(directoryLease) {} }
                let request = try SecurityInput.decode(ContainerRequest.self, data: data, allowedKeys: ContainerRequest.allowedFields, maximumBytes: 8192)
                let result = try await worker.request(request)
                let encoded = try ContainerWire.encode(result)
                guard encoded.count <= 1024 * 1024 else { throw ContainerFailure("容器响应超过上限。") }
                reply(encoded, nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }
}
private final class ContainerDelegate: NSObject, NSXPCListenerDelegate {
    let worker: ContainerWorker
    init(_ worker: ContainerWorker) { self.worker = worker }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let parent = Bundle.main.object(forInfoDictionaryKey: "MacoParentBundleIdentifier") as? String,
              let team = Bundle.main.object(forInfoDictionaryKey: "MacoDevelopmentTeam") as? String,
              let host = Bundle(url: Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())?.bundleIdentifier,
              host == parent || host == parent + ".background-agent",
              BackgroundClientIdentity.accepts(connection, parent: host, team: team) else { return false }
        connection.exportedInterface = NSXPCInterface(with: MacoContainerXPC.self); connection.exportedObject = ContainerService(worker); connection.resume(); return true
    }
}
guard let group = Bundle.main.object(forInfoDictionaryKey: "MacoBackgroundGroupIdentifier") as? String,
      let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { exit(1) }
let directory = container.appendingPathComponent("ContainerManagement")
let worker = ContainerWorker(store: .init(directory: directory), log: OperationLog(directory: directory.appendingPathComponent("Logs")))
private let delegate = ContainerDelegate(worker)
let listener = NSXPCListener.service(); listener.delegate = delegate
withExtendedLifetime(delegate) { listener.resume() }
