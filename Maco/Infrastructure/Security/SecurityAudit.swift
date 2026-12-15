import Foundation

/// Redaction is applied when writing AND reading logs, including old records.
/// Only operational metadata belongs in logs; this is a second line of defense.
enum SecurityAudit {
    static let redacted = "[REDACTED]"
    private static let patterns: [NSRegularExpression] = [
        #"(?i)["'](?:password|secret|token|access[_-]?token|api[_-]?key|session[_-]?token)["']\s*[:=]\s*(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')"#,
        #"(?i)\bBearer[ \t]+[A-Za-z0-9._~+/=-]+"#,
        #"\b(?:sk-|sess-)[A-Za-z0-9_-]{8,}"#,
        #"(?<![A-Za-z0-9_-])[A-Za-z0-9_-]{43}(?![A-Za-z0-9_-])"#,
        #"(?i)(?:[\"']?)(?:access[_-]?token|api[_-]?key|token|password|secret|session[_-]?token|(?:__Secure-)?next-auth\.session-token)(?:[\"']?)[ \t]*[:=][ \t]*[\"']?[^\s\"'&,;}]+"#
    ].map { try! NSRegularExpression(pattern: $0) }
    static func text(_ value: String, maximumBytes: Int = 4096) -> String {
        guard (1...(2 * 1024 * 1024)).contains(maximumBytes) else { return "[OMITTED]" }
        // Scan beyond the output boundary so truncation cannot leave a credential prefix visible.
        var result = String(decoding: value.utf8.prefix(maximumBytes + 512), as: UTF8.self)
        result.unicodeScalars.removeAll { (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) || $0.value == 0 }
        for pattern in patterns { result = pattern.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: redacted) }
        return String(decoding: result.utf8.prefix(maximumBytes), as: UTF8.self)
    }
    static func fields(_ value: [String: Any]) -> [String: Any] { sanitize(value, depth: 0) as? [String: Any] ?? [:] }
    private static func sensitive(_ key: String) -> Bool {
        let normalized = key.lowercased().filter(\.isLetter)
        return ["token", "password", "secret", "authorization", "cookie", "apikey", "bookmark", "credential", "privatekey"].contains { normalized.contains($0) }
    }
    private static func sanitize(_ value: Any, depth: Int) -> Any {
        guard depth <= 6 else { return "[TRUNCATED]" }
        if let object = value as? [String: Any] {
            var result: [String: Any] = [:]
            for key in object.keys.sorted().prefix(64) {
                let safeKey = text(key, maximumBytes: 160)
                guard result[safeKey] == nil else { continue }
                result[safeKey] = sensitive(key) ? redacted : sanitize(object[key]!, depth: depth + 1)
            }
            return result
        }
        if let array = value as? [Any] { return array.prefix(64).map { sanitize($0, depth: depth + 1) } }
        if let string = value as? String { return text(string) }
        if let number = value as? NSNumber { return number.doubleValue.isFinite ? number : NSNull() }
        if let date = value as? Date { return ISO8601DateFormatter().string(from: date) }
        if value is NSNull { return NSNull() }
        return "[OMITTED]"
    }
}
