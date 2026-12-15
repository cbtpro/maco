import Foundation

struct WebHTTPRequest {
    let method: String
    let target: String
    let headers: [String: String]
    let body: Data
    var peerAddress: String? = nil // Set only by the transport, never from HTTP headers.
    var components: URLComponents? { URLComponents(string: "http://maco.invalid" + target) }
    var path: String { components?.path ?? "" }
    static let maximumHeader = 16 * 1024
    static let maximumBody = 64 * 1024
    static func parse(_ data: Data) throws -> Self? {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)) else {
            if data.count > maximumHeader { throw WebManagementFailure(status: 431, message: "请求头过大。") }
            return nil
        }
        guard split.lowerBound <= maximumHeader,
              let text = String(data: data[..<split.lowerBound], encoding: .utf8), !text.contains("\0") else { throw WebManagementFailure.invalid }
        let lines = text.components(separatedBy: "\r\n")
        let first = (lines.first ?? "").split(separator: " ", omittingEmptySubsequences: false)
        guard first.count == 3, first[2] == "HTTP/1.1", ["GET", "POST", "PUT", "DELETE"].contains(String(first[0])),
              WebRequestSecurity.canonicalTarget(String(first[1])) else { throw WebManagementFailure.invalid }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw WebManagementFailure.invalid }
            let key = String(line[..<colon]).lowercased()
            guard !key.isEmpty, key.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }), headers[key] == nil else { throw WebManagementFailure.invalid }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw WebManagementFailure.invalid }
            headers[key] = value
        }
        guard headers["host"] != nil, headers["transfer-encoding"] == nil, headers["expect"] == nil else { throw WebManagementFailure.invalid }
        let rawLength = headers["content-length"] ?? "0"
        guard !rawLength.isEmpty, rawLength.utf8.allSatisfy({ (48...57).contains($0) }), let length = Int(rawLength), length <= maximumBody else { throw WebManagementFailure(status: 413, message: "请求内容过大。") }
        let end = split.upperBound + length
        guard data.count >= end else { return nil }
        // One request per connection; rejecting pipelining avoids ambiguous HTTP framing.
        guard data.count == end else { throw WebManagementFailure.invalid }
        return .init(method: String(first[0]), target: String(first[1]), headers: headers, body: data[split.upperBound..<end])
    }
}
struct WebHTTPResponse {
    var status = 200
    var type = "application/json; charset=utf-8"
    var body: Data
    var retryAfter: Int? = nil
    static func json<T: Encodable>(_ value: T, status: Int = 200) throws -> Self { .init(status: status, body: try WebJSON.encode(value)) }
    static func error(_ status: Int, _ message: String) -> Self { (try? .json(["error": SecurityAudit.text(message, maximumBytes: 1024)], status: status)) ?? .init(status: 500, body: Data()) }
    var wire: Data {
        let reasons = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 409: "Conflict", 413: "Content Too Large", 429: "Too Many Requests", 431: "Request Header Fields Too Large", 500: "Internal Server Error", 503: "Service Unavailable"]
        let safeType = type.utf8.allSatisfy { $0 >= 32 && $0 < 127 } ? type : "application/octet-stream"
        let retry = retryAfter.map { "Retry-After: \(max(1, min(60, $0)))\r\n" } ?? ""
        let header = "HTTP/1.1 \(status) \(reasons[status] ?? "Error")\r\nContent-Type: \(safeType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\nContent-Security-Policy: default-src 'self'; object-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; frame-ancestors 'none'; form-action 'self'\r\nX-Frame-Options: DENY\r\nCross-Origin-Opener-Policy: same-origin\r\nCross-Origin-Resource-Policy: same-origin\r\nPermissions-Policy: camera=(), microphone=(), geolocation=(), payment=(), usb=()\r\nX-Permitted-Cross-Domain-Policies: none\r\nX-DNS-Prefetch-Control: off\r\n\(retry)\r\n"
        return Data(header.utf8) + body
    }
}
