import CryptoKit
import Darwin
import Foundation
import Security

/// Platform security libraries are the cryptographic foundation; no custom cipher,
/// random generator or password protocol is implemented here.
enum SecurityPrimitives {
    static func opaqueToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw SecurityValidationFailure.invalid }
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func digest(_ value: String) -> String { SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined() }
    static func constantTimeEqual(_ first: String, _ second: String) -> Bool {
        let a = Array(first.utf8), b = Array(second.utf8)
        guard a.count == b.count else { return false } // The digest length is public.
        guard !a.isEmpty else { return true }
        return a.withUnsafeBytes { left in b.withUnsafeBytes { right in timingsafe_bcmp(left.baseAddress!, right.baseAddress!, a.count) == 0 } }
    }
    static func validToken(_ value: String) -> Bool { value.utf8.count == 43 && value.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 } }
    static func validDigest(_ value: String) -> Bool { value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }
}
enum SecurityValidationFailure: LocalizedError {
    case invalid
    var errorDescription: String? { "安全校验未通过，请检查输入或私有文件权限。" }
}
