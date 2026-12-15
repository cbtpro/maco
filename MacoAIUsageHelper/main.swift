import Foundation

private final class UsageDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let parent = Bundle.main.object(forInfoDictionaryKey: "MacoParentBundleIdentifier") as? String,
              let team = Bundle.main.object(forInfoDictionaryKey: "MacoDevelopmentTeam") as? String,
              let host = Bundle(url: Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())?.bundleIdentifier,
              host == parent || host == parent + ".background-agent",
              BackgroundClientIdentity.accepts(connection, parent: host, team: team) else { return false }
        connection.exportedInterface = NSXPCInterface(with: host == parent ? MacoAIUsageXPC.self : MacoAIUsageReadingXPC.self)
        connection.exportedObject = AIUsageWorker()
        connection.resume()
        return true
    }
}
private let delegate = UsageDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
withExtendedLifetime(delegate) { listener.resume() }
