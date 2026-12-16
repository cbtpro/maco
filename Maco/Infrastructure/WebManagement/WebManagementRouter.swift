import Foundation

actor WebManagementRouter {
    let access: WebAccessStore
    let service: WebManagementProviding
    let assets: URL
    let log: OperationLog
    private var limiter = SecurityRateLimiter()
    private var activeRequests = 0
    init(access: WebAccessStore, service: WebManagementProviding, assets: URL, log: OperationLog) {
        self.access = access; self.service = service; self.assets = assets; self.log = log
    }
    func handle(_ request: WebHTTPRequest) async -> WebHTTPResponse {
        do {
            let settings = await access.configuration()
            guard settings.enabled else { return .error(503, "Web 服务已关闭。") }
            guard WebRequestSecurity.canonicalTarget(request.target) else { return .error(400, "请求路径无效。") }
            let peer = request.peerAddress ?? "unknown"
            guard limiter.admit("peer:" + peer, limit: 80, interval: 1) else { return throttled() }
            guard Self.validHost(request.headers["host"], allowLAN: settings.allowLAN) else { return .error(403, "Host 无效。") }
            let path = request.path
            let isPublicNavigation = request.method == "GET" && ["/", "/ai", "/ai/skill.md", "/app.js", "/containers.js", "/app.css"].contains(path)
            if !isPublicNavigation {
                if let origin = request.headers["origin"], origin != "http://" + (request.headers["host"] ?? "") { return .error(403, "不允许跨站访问。") }
                if request.headers["sec-fetch-site"] == "cross-site" { return .error(403, "不允许跨站访问。") }
            }
            let token = try WebRequestSecurity.credential(request)
            let staticFiles = ["/": "index.html", "/ai": "index.html", "/app.js": "app.js", "/containers.js": "containers.js", "/app.css": "app.css"]
            if request.method == "GET", let name = staticFiles[path] {
                let body = try Data(contentsOf: assets.appendingPathComponent(name))
                return .init(type: name.hasSuffix(".js") ? "text/javascript; charset=utf-8" : (name.hasSuffix(".css") ? "text/css; charset=utf-8" : "text/html; charset=utf-8"), body: body)
            }
            guard let grant = await access.authenticate(token) else {
                if limiter.admit("audit:" + peer, limit: 4, interval: 60) { log.write("security.web.authentication_rejected") }
                return limiter.admit("auth-failure:" + peer, limit: 8, interval: 60)
                    ? .error(401, "令牌无效、过期或已撤销。请在 Maco 中重新打开 Web 管理。") : throttled()
            }
            guard !grant.permissions.contains(.administrator) || WebRequestSecurity.loopbackPeer(request.peerAddress) else {
                return .error(403, "管理会话仅允许本机访问；局域网请使用单独授权的分享令牌或加密隧道。")
            }
            guard limiter.admit("grant:" + grant.id.uuidString, limit: 40, interval: 1) else { return throttled() }
            let control = grant.permissions.contains(.administrator) && path.hasPrefix("/api/v1/access")
            guard control || activeRequests < 6 else { return throttled() }
            if !control { activeRequests += 1 }
            defer { if !control { activeRequests -= 1 } }
            if path == "/ai/skill.md", request.method == "GET" {
                // Plain text keeps Markdown readable in browsers instead of triggering a download.
                return .init(type: "text/plain; charset=utf-8", body: Data(WebSkillDocument.render(host: request.headers["host"]!, token: token, grant: grant).utf8))
            }
            guard grant.permissions.contains(.read) else { return .error(403, "缺少查看权限。") }
            if request.method != "GET" {
                guard request.headers["content-type"]?.split(separator: ";").first == "application/json" else { return .error(400, "请发送 application/json。") }
            }
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count >= 3, parts[0] == "api", parts[1] == "v1" else { return .error(404, "接口不存在。") }
            if parts == ["api", "v1", "containers", "query"], request.method == "POST" {
                var command = try SecurityInput.decode(ContainerRequest.self, data: request.body, allowedKeys: ContainerRequest.allowedFields)
                let permission: WebPermission = command.action == .lifecycle ? .containersManage : .containersRead
                if !grant.permissions.contains(.administrator) { try require(grant, permission) }
                command.owner = "web:" + grant.id.uuidString
                let result = try await service.containerOperation(command)
                if command.action == .lifecycle { audit("containers.lifecycle", grant, fields: ["operationID": command.operationID?.uuidString ?? ""]) }
                return try .json(result, status: command.action == .lifecycle ? 202 : 200)
            }
            if request.method == "GET", parts.count == 3 {
                switch parts[2] {
                case "session": return try .json(WebAccessSummary(grant))
                case "server": return try .json(["addresses": ["http://127.0.0.1:\(WebHTTPServer.port)"] + (settings.allowLAN ? WebNetworkAddresses.lan() : [])])
                case "system", "usage", "automations", "logs": return .init(body: try await service.read(parts[2]))
                case "access":
                    try require(grant, .administrator); return try .json(await access.summaries())
                case "files":
                    var command = WebFileCommand(action: .catalog); command.ownerID = grant.id
                    return .init(body: try await service.fileOperation(command))
                default: break
                }
            }
            if parts[2] == "access" {
                try require(grant, .administrator)
                if request.method == "POST", parts.count == 3 {
                    let issued = try await access.issue(SecurityInput.decode(WebTokenRequest.self, data: request.body, allowedKeys: WebTokenRequest.allowedFields))
                    audit("access.created", grant, fields: ["issuedID": issued.access.id.uuidString])
                    return try .json(issued, status: 202)
                }
                if request.method == "DELETE", parts.count == 4, let id = UUID(uuidString: parts[3]) {
                    try await access.revoke(id); audit("access.revoked", grant, fields: ["revokedID": id.uuidString]); return try .json(["ok": true])
                }
            }
            if parts[2] == "automations" {
                try require(grant, .automation)
                let id = parts.count >= 4 ? UUID(uuidString: parts[3]) : nil
                if parts.count == 5, parts[4] == "run", request.method == "POST", let id {
                    let result = try await service.runAutomation(id); audit("automation.run", grant, fields: ["taskID": id.uuidString]); return .init(status: 202, body: result)
                }
                if parts.count == 3 && request.method == "POST" || parts.count == 4 && request.method == "PUT" && id != nil {
                    let edit = try SecurityInput.decode(WebAutomationEdit.self, data: request.body, allowedKeys: WebAutomationEdit.allowedFields)
                    guard SecurityInput.displayName(edit.name, maximumBytes: 160), edit.interval.isFinite, (60...86400).contains(edit.interval) else { throw WebManagementFailure.invalid }
                    let result = try await service.editAutomation(id, edit: edit); audit("automation.saved", grant); return .init(body: result)
                }
                if parts.count == 4, request.method == "DELETE", let id {
                    let result = try await service.editAutomation(id, edit: nil); audit("automation.deleted", grant); return .init(body: result)
                }
            }
            if parts[2] == "files", parts.count == 4, request.method == "POST", parts[3] == "command" {
                var command = try SecurityInput.decode(WebFileCommand.self, data: request.body, allowedKeys: WebFileCommand.allowedFields)
                if ![.catalog, .history, .jobs].contains(command.action) { try require(grant, .files) }
                command.ownerID = grant.id // Never trust a caller-supplied owner.
                let result = try await service.fileOperation(command)
                audit("files." + command.action.rawValue, grant); return .init(status: 202, body: result)
            }
            return .error(404, "接口不存在。")
        } catch let error as ContainerFailure {
            return (try? .json(["error": SecurityAudit.text(error.localizedDescription, maximumBytes: 1024),
                                "connectionState": ContainerConnectionState.classify(error.localizedDescription).rawValue], status: 503)) ?? .error(503, "容器服务不可用。")
        } catch let error as WebManagementFailure { return .error(error.status, error.message) }
        catch is SecurityValidationFailure { return .error(400, "请求 JSON 包含无效、重复、过深或不支持的字段。") }
        catch is DecodingError { return .error(400, "请求 JSON 格式或字段无效。") }
        catch { return .error(503, "后台操作未完成，请查看 Maco 操作日志。") }
    }
    private func require(_ grant: WebAccessGrant, _ permission: WebPermission) throws {
        guard grant.permissions.contains(permission) else { throw WebManagementFailure(status: 403, message: "此令牌没有该操作权限。") }
    }
    private func audit(_ event: String, _ grant: WebAccessGrant, fields: [String: Any] = [:]) {
        var fields = fields; fields["accessID"] = grant.id.uuidString
        log.write("web." + event, fields: fields) // No URL, headers, bodies or secret values.
    }
    private func throttled() -> WebHTTPResponse {
        var response = WebHTTPResponse.error(429, "请求过于频繁或后台繁忙，请稍后重试。")
        response.retryAfter = 2; return response
    }
    static func validHost(_ host: String?, allowLAN: Bool) -> Bool { WebRequestSecurity.validHost(host, allowLAN: allowLAN) }
}
