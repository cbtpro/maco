import Foundation

enum ContainerDecoding {
    static func lines<T: Decodable>(_ type: T.Type, _ data: Data) throws -> [T] {
        guard data.count <= 2 * 1024 * 1024 else { throw ContainerFailure("容器响应超过上限。") }
        return try data.split(separator: 10).filter { !$0.allSatisfy { $0 == 32 || $0 == 13 } }.map { try JSONDecoder().decode(type, from: Data($0)) }
    }
    static func percent(_ value: String) -> Double? {
        guard let number = Double(value.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)), number.isFinite, number >= 0 else { return nil }
        return number
    }
    static func size(_ value: String) -> Int64? {
        let text = value.trimmingCharacters(in: .whitespaces)
        guard let range = text.range(of: #"^[0-9]+(?:\.[0-9]+)?\s*[A-Za-z]+"#, options: .regularExpression) else { return nil }
        let part = String(text[range]); let number = part.prefix { $0.isNumber || $0 == "." }
        guard let amount = Double(number), amount.isFinite, amount >= 0 else { return nil }
        let unit = part.dropFirst(number.count).trimmingCharacters(in: .whitespaces).lowercased()
        let units: [String: Double] = ["b": 1, "kb": 1e3, "mb": 1e6, "gb": 1e9, "tb": 1e12, "kib": 1024, "mib": 1048576, "gib": 1073741824, "tib": 1099511627776]
        guard let multiplier = units[unit], amount * multiplier < Double(Int64.max) else { return nil }
        return Int64(amount * multiplier)
    }
    static func validID(_ id: String) -> Bool { id.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }
    static func safeMessage(_ data: Data) -> String {
        let text = String(decoding: data.suffix(2048), as: UTF8.self)
            .replacingOccurrences(of: #"\u001B\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
        return String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) || $0 == "\n" }.map(String.init).joined().prefix(1000))
    }
}
