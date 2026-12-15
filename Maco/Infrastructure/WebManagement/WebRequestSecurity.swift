import Foundation

enum WebRequestSecurity {
    static func canonicalTarget(_ target: String) -> Bool {
        guard target.utf8.count <= 4096, target.hasPrefix("/"), !target.hasPrefix("//"),
              target.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }), !target.contains("#"), !target.contains("\\"),
              let url = URLComponents(string: "http://maco.invalid" + target), url.host == "maco.invalid", url.user == nil else { return false }
        let path = String(target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0])
        guard !path.contains("%"), !path.contains("//"), !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return false }
        // Reject malformed escaping in the query without decoding the path again.
        let bytes = Array(target.utf8)
        for (i, value) in bytes.enumerated() where value == 37 {
            guard i + 2 < bytes.count, bytes[(i+1)...(i+2)].allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return false }
        }
        return true
    }
    static func credential(_ request: WebHTTPRequest) throws -> String {
        let query = request.components?.queryItems ?? []
        let tokens = query.filter { $0.name.lowercased() == "token" }
        guard tokens.isEmpty || (request.method == "GET" && request.path == "/ai/skill.md" && tokens.count == 1 && tokens[0].name == "token"),
              !query.contains(where: { ["access_token", "api_key", "apikey", "session", "password", "authorization"].contains($0.name.lowercased()) }) else { throw WebManagementFailure(status: 400, message: "请使用 Authorization 请求头传递凭据。") }
        if let header = request.headers["authorization"] {
            guard tokens.isEmpty else { throw WebManagementFailure.invalid }
            let parts = header.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].lowercased() == "bearer", SecurityPrimitives.validToken(String(parts[1])) else { throw WebManagementFailure(status: 401, message: "访问令牌格式无效。") }
            return String(parts[1])
        }
        return tokens.first?.value ?? ""
    }
    static func validHost(_ host: String?, allowLAN: Bool) -> Bool {
        guard let host, host.hasSuffix(":\(WebHTTPServer.port)") else { return false }
        let address = String(host.dropLast(":\(WebHTTPServer.port)".count))
        if address == "127.0.0.1" || address == "localhost" { return true }
        guard allowLAN, let pieces = ipv4(address) else { return false }
        return pieces[0] == 10 || (pieces[0] == 192 && pieces[1] == 168) || (pieces[0] == 172 && (16...31).contains(pieces[1])) || (pieces[0] == 169 && pieces[1] == 254)
    }
    static func loopbackPeer(_ address: String?) -> Bool {
        guard let address else { return false }
        if address == "::1" { return true }
        return ipv4(address)?.first == 127
    }
    private static func ipv4(_ text: String) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var result: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(part), (0...255).contains(number), String(number) == part else { return nil }
            result.append(number)
        }
        return result
    }
}
