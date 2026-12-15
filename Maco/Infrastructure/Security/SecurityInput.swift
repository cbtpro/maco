import Foundation

/// Shared input boundaries. Foundation performs JSON grammar and string decoding;
/// the preflight only bounds nesting and rejects ambiguous duplicate object keys.
enum SecurityInput {
    static func displayName(_ value: String, maximumBytes: Int = 120) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= maximumBytes && !value.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) || (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value)
        }
    }
    static func jsonObject(_ data: Data, maximumBytes: Int = 64 * 1024, allowedKeys: Set<String>? = nil) throws -> [String: Any] {
        guard !data.isEmpty, data.count <= maximumBytes else { throw SecurityValidationFailure.invalid }
        let bytes = Array(data)
        var depth = 0, quoted = false, escaped = false
        for byte in bytes {
            if quoted {
                if escaped { escaped = false } else if byte == 92 { escaped = true } else if byte == 34 { quoted = false }
            } else if byte == 34 { quoted = true }
            else if byte == 123 || byte == 91 { depth += 1; guard depth <= 24 else { throw SecurityValidationFailure.invalid } }
            else if byte == 125 || byte == 93 { depth -= 1; guard depth >= 0 else { throw SecurityValidationFailure.invalid } }
        }
        guard depth == 0, !quoted,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw SecurityValidationFailure.invalid }
        if let allowedKeys { guard Set(object.keys).isSubset(of: allowedKeys) else { throw SecurityValidationFailure.invalid } }
        struct Frame { var keys: Set<String>?; var expectsKey: Bool }
        var stack: [Frame] = [], start: Int?, stringEscaped = false
        for (index, byte) in bytes.enumerated() {
            if let beginning = start {
                if stringEscaped { stringEscaped = false; continue }
                if byte == 92 { stringEscaped = true; continue }
                if byte == 34 {
                    if let last = stack.indices.last, stack[last].expectsKey, stack[last].keys != nil {
                        let keyData = Data(bytes[beginning...index])
                        guard let key = try JSONSerialization.jsonObject(with: keyData, options: .fragmentsAllowed) as? String,
                              stack[last].keys!.insert(key).inserted else { throw SecurityValidationFailure.invalid }
                        stack[last].expectsKey = false
                    }
                    start = nil
                }
                continue
            }
            switch byte {
            case 34: start = index
            case 123: stack.append(.init(keys: [], expectsKey: true))
            case 91: stack.append(.init(keys: nil, expectsKey: false))
            case 125, 93: guard !stack.isEmpty else { throw SecurityValidationFailure.invalid }; stack.removeLast()
            case 44: if let last = stack.indices.last, stack[last].keys != nil { stack[last].expectsKey = true }
            default: break
            }
        }
        return object
    }
    static func decode<T: Decodable>(_ type: T.Type, data: Data, allowedKeys: Set<String>, maximumBytes: Int = 64 * 1024) throws -> T {
        _ = try jsonObject(data, maximumBytes: maximumBytes, allowedKeys: allowedKeys)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}

/// Bounded fixed-window buckets; no identities or request contents are logged here.
struct SecurityRateLimiter {
    private struct Bucket { var started: TimeInterval; var count: Int; var used: TimeInterval }
    private var buckets: [String: Bucket] = [:]
    let maximumKeys: Int
    init(maximumKeys: Int = 512) { self.maximumKeys = max(1, maximumKeys) }
    mutating func admit(_ key: String, limit: Int, interval: TimeInterval, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard limit > 0, interval > 0, now.isFinite else { return false }
        if buckets[key] == nil, buckets.count >= maximumKeys, let oldest = buckets.min(by: { $0.value.used < $1.value.used })?.key { buckets.removeValue(forKey: oldest) }
        var value = buckets[key] ?? .init(started: now, count: 0, used: now)
        if now < value.started || now - value.started >= interval { value.started = now; value.count = 0 }
        value.used = now
        let permitted = value.count < limit
        if permitted { value.count += 1 }
        buckets[key] = value; return permitted
    }
    var retainedKeys: Int { buckets.count }
}
