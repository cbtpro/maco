import Foundation
import Security
import os

private final class BackgroundAgentService: NSObject, BackgroundAgentXPC {
    let scheduler: BackgroundScheduler
    let web: WebManagementController
    let bridge: WebNativeBridge
    init(_ scheduler: BackgroundScheduler, web: WebManagementController, bridge: WebNativeBridge) { self.scheduler = scheduler; self.web = web; self.bridge = bridge }
    func webServiceStatus(reply: @escaping (Data?, String?) -> Void) {
        Task { do { reply(try await web.status(), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func configureWebService(_ enabled: Bool, allowLAN: Bool, reply: @escaping (String?) -> Void) {
        Task { do { try await web.configure(enabled, allowLAN: allowLAN); reply(nil) } catch { reply(error.localizedDescription) } }
    }
    func openWebManagement(reply: @escaping (Data?, String?) -> Void) {
        Task { do { reply(try await web.open(), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func registerWebFileOperations(_ endpoint: NSXPCListenerEndpoint, reply: @escaping () -> Void) {
        Task { await bridge.register(endpoint); reply() }
    }
    func systemSnapshot(reply: @escaping (Data?, String?) -> Void) {
        Task.detached(priority: .utility) {
            do { reply(try JSONEncoder().encode(SystemMetricsSampler.sample()), nil) }
            catch { reply(nil, error.localizedDescription) }
        }
    }
    func scheduleState(reply: @escaping (Data?, String?) -> Void) {
        Task { do { reply(try await scheduler.snapshot(), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func replaceSchedules(_ data: Data, reply: @escaping (String?) -> Void) {
        Task { do { try await scheduler.replace(data); reply(nil) } catch { reply(error.localizedDescription) } }
    }
    func runScheduledTask(_ id: String, reply: @escaping (String?) -> Void) {
        guard let id = UUID(uuidString: id) else { reply(BackgroundTaskError.invalidConfiguration.localizedDescription); return }
        Task { do { try await scheduler.run(id); reply(nil) } catch { reply(error.localizedDescription) } }
    }
}
private final class BackgroundAgentDelegate: NSObject, NSXPCListenerDelegate {
    let service: BackgroundAgentService
    let parent: String
    let team: String
    init(service: BackgroundAgentService, parent: String, team: String) { self.service = service; self.parent = parent; self.team = team }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard BackgroundClientIdentity.accepts(connection, parent: parent, team: team) else { return false }
        connection.exportedInterface = NSXPCInterface(with: BackgroundAgentXPC.self)
        connection.exportedObject = service
        connection.resume()
        return true
    }
}

let logger = Logger(subsystem: "com.chenbitao.maco", category: "BackgroundAgent")
do {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "MacoBackgroundGroupIdentifier") as? String,
          let parent = Bundle.main.object(forInfoDictionaryKey: "MacoParentBundleIdentifier") as? String,
          let team = Bundle.main.object(forInfoDictionaryKey: "MacoDevelopmentTeam") as? String,
          parent.range(of: #"^[A-Za-z0-9.-]+$"#, options: .regularExpression) != nil,
          team.range(of: #"^[A-Z0-9]+$"#, options: .regularExpression) != nil,
          let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { throw BackgroundTaskError.invalidConfiguration }
    let scheduler = try BackgroundScheduler(store: .init(directory: container.appendingPathComponent("BackgroundTasks")))
    let bridge = WebNativeBridge()
    let web = WebManagementController(directory: container.appendingPathComponent("BackgroundTasks"), service: BackgroundManagementService(scheduler: scheduler, bridge: bridge, directory: container.appendingPathComponent("BackgroundTasks")))
    let service = BackgroundAgentService(scheduler, web: web, bridge: bridge)
    Task { await web.restore() }
    let delegate = BackgroundAgentDelegate(service: service, parent: parent, team: team)
    let listener = NSXPCListener(machServiceName: group + ".background-agent")
    listener.delegate = delegate
    listener.resume()
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    timer.schedule(deadline: .now(), repeating: 5, leeway: .seconds(1))
    timer.setEventHandler { Task { await scheduler.tick() } }
    timer.resume()
    logger.info("Background scheduler started")
    withExtendedLifetime((listener, delegate, timer)) { dispatchMain() }
} catch {
    logger.error("Background scheduler stopped: \(error.localizedDescription, privacy: .public)")
    exit(EXIT_FAILURE)
}
