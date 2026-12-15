import Darwin
import Foundation

actor WebManagementController {
    let access: WebAccessStore?
    let router: WebManagementRouter?
    private let log: OperationLog
    private let server = WebHTTPServer()
    private var listening = false
    private var busy = false
    private var error: String?
    init(directory: URL, service: WebManagementProviding) {
        log = OperationLog(directory: directory.appendingPathComponent("Logs"))
        do {
            let access = try WebAccessStore(directory: directory.appendingPathComponent("WebManagement"))
            self.access = access
            router = WebManagementRouter(access: access, service: service,
                assets: Bundle.main.resourceURL!.appendingPathComponent("WebManagement"), log: log)
        } catch {
            access = nil; router = nil
            self.error = "Web 配置无法读取，原文件已保留；请修复 web-access.json 后重新启动后台服务。自动化调度不受影响。"
            log.write("web.configuration_failed")
        }
    }

    func restore() async {
        guard let access else { return }
        let configuration = await access.configuration()
        if configuration.enabled { do { try await configure(true, allowLAN: configuration.allowLAN) } catch {} }
    }
    func status() async throws -> Data {
        guard let access else { return try JSONEncoder().encode(WebServiceStatus(enabled: false, listening: false, allowLAN: false, addresses: [], error: error)) }
        let value = await access.configuration()
        return try JSONEncoder().encode(WebServiceStatus(enabled: value.enabled, listening: listening, allowLAN: value.allowLAN,
            addresses: ["http://127.0.0.1:\(WebHTTPServer.port)"] + (value.allowLAN ? WebNetworkAddresses.lan() : []), error: error))
    }
    func configure(_ enabled: Bool, allowLAN: Bool) async throws {
        guard let access, let router else { throw WebManagementFailure(status: 503, message: error ?? "Web 配置不可用。") }
        guard !busy else { throw WebManagementFailure(status: 409, message: "Web 服务正在切换。") }
        busy = true; defer { busy = false }
        await server.stop(); listening = false; error = nil
        try await access.setEnabled(enabled, allowLAN: allowLAN)
        log.write("web.service_configured", fields: ["enabled": enabled, "allowLAN": allowLAN])
        guard enabled else { return }
        do {
            let router = router
            try await server.start(allowLAN: allowLAN, handler: { await router.handle($0) }, failed: { Task { await self.didFail() } })
            listening = true
        } catch {
            self.error = error.localizedDescription
            throw error
        }
    }
    private func didFail() { listening = false; error = "Web 监听已中断，请关闭后重新开启服务。" }
    func open() async throws -> Data {
        guard listening, let access else { throw WebManagementFailure(status: 503, message: "请先开启 Web 服务。") }
        let issued = try await access.issue(.init(name: "Maco browser", lifetime: 43200, automation: true, files: true), administrator: true)
        log.write("web.management_session_issued", fields: ["accessID": issued.access.id.uuidString])
        return try JSONEncoder().encode(issued)
    }
}
