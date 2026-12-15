import CryptoKit
import Foundation

@MainActor
final class OpenAILoginViewModel: ObservableObject {
    @Published private(set) var connecting = false
    @Published private(set) var completed = false
    @Published private(set) var error: String?
    @Published var origin = "https://platform.openai.com"
    @Published var loading = false
    @Published private(set) var importStatus: String?
    func importedStorage(count: Int) { importStatus = L10n.format("已导入 %d 项 OpenAI 本地存储，正在等待网页恢复登录。", count) }
    func storageImportFailed(restored: Bool) {
        error = restored ? "网页本地存储导入失败，原内容已恢复。" : "网页本地存储导入失败，未能完整恢复 Maco 网页原内容；源浏览器未改变。"
    }
    var onConnected: (() -> Void)?
    private let connect: (AIUsageCredential) async throws -> Void
    private var active = true
    private var lastFingerprint: String?
    private var lastAttempt = Date.distantPast
    init(connect: @escaping (AIUsageCredential) async throws -> Void) { self.connect = connect }
    func accept(_ credential: AIUsageCredential) {
        guard active, !connecting, !completed else { return }
        let fingerprint = SHA256.hash(data: Data((credential.token + "\n" + (credential.organization ?? "")).utf8)).map { String(format: "%02x", $0) }.joined()
        guard fingerprint != lastFingerprint || Date().timeIntervalSince(lastAttempt) >= 15 else { return }
        lastFingerprint = fingerprint; lastAttempt = Date(); connecting = true; error = nil
        Task {
            do {
                try await connect(credential)
                connecting = false; completed = true
                OperationLog.shared.write("ai_usage.openai_login_connected", fields: ["provider": "openaiAPI"])
                onConnected?()
            } catch {
                connecting = false
                self.error = (error as? AIUsageError ?? .network).localizedDescription
            }
        }
    }
    func navigationFailed() { loading = false; error = "OpenAI 网页未能加载，请检查网络后重试。" }
    func retry() { error = nil; lastFingerprint = nil }
    func close() { active = false; lastFingerprint = nil }
}
