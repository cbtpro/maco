import Foundation
import AppKit
import SwiftUI

protocol BrowserLoginImportServing {
    func profiles() async throws -> [BrowserStorageProfile]
    func read(_ id: String) async throws -> OpenAIBrowserStorage
}
struct LiveBrowserLoginImportService: BrowserLoginImportServing {
    func profiles() async throws -> [BrowserStorageProfile] {
        let response: (Data?, String?) = try await AIUsageHelperClient.call { proxy, finish in proxy.browserStorageProfiles { finish(($0, $1)) } }
        if let error = response.1 { throw BrowserStorageError(rawValue: error) ?? .unavailable }
        guard let data = response.0, data.count <= 128 * 1024,
              let value = try? JSONDecoder().decode([BrowserStorageProfile].self, from: data), value.count <= 128 else { throw BrowserStorageError.invalidData }
        return value
    }
    func read(_ id: String) async throws -> OpenAIBrowserStorage {
        let response: (Data?, String?) = try await AIUsageHelperClient.call { proxy, finish in proxy.importOpenAIBrowserStorage(id) { finish(($0, $1)) } }
        if let error = response.1 { throw BrowserStorageError(rawValue: error) ?? .invalidData }
        guard let data = response.0, data.count <= 2 * 1024 * 1024,
              let payload = try? JSONDecoder().decode(OpenAIBrowserStorage.self, from: data) else { throw BrowserStorageError.invalidData }
        try payload.validate(); return payload
    }
}
@MainActor
final class BrowserLoginImportViewModel: ObservableObject {
    @Published private(set) var profiles: [BrowserStorageProfile] = []
    @Published var selection: String?
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    private let service: BrowserLoginImportServing
    init(service: BrowserLoginImportServing = LiveBrowserLoginImportService()) { self.service = service }
    var selected: BrowserStorageProfile? { profiles.first { $0.id == selection } }
    func reload() async {
        guard !busy else { return }; busy = true; defer { busy = false }
        do {
            profiles = try await service.profiles()
            if !profiles.contains(where: { $0.id == selection }) { selection = profiles.count == 1 ? profiles.first?.id : nil }
            error = profiles.isEmpty ? "未找到支持的浏览器资料；当前支持 Chrome、Edge、Brave、Arc、Chromium 和 Vivaldi。" : nil
        } catch { self.error = mapped(error).localizedDescription }
    }
    func authorizeBrowserDirectory() async {
        do {
            let authorized = try DirectoryPermissionPicker.authorize(UserDirectories.home.appendingPathComponent("Library/Application Support", isDirectory: true),
                message: "允许只读访问此目录以自动识别浏览器资料，并导入 OpenAI 平台本地存储。不会导入密码库、Cookie 或其他网站数据。", prompt: "授权浏览器资料目录")
            if authorized { await reload() }
        } catch { self.error = error.localizedDescription }
    }
    private func mapped(_ error: Error) -> BrowserStorageError {
        if let error = error as? BrowserStorageError { return error }
        if let error = error as? AIUsageError { return error == .timeout ? .timeout : .serviceUnavailable }
        return .invalidData
    }
    func performImport(_ apply: (OpenAIBrowserStorage) throws -> Void) async -> Bool {
        guard !busy, let selected else { return false }
        guard !selected.running else { error = BrowserStorageError.running.localizedDescription; return false }
        busy = true; defer { busy = false }
        OperationLog.shared.write("ai_usage.browser_import_started", fields: ["browser": selected.browser.rawValue, "profile": selected.directory])
        do {
            let payload = try await service.read(selected.id)
            guard !Task.isCancelled else { return false }
            try payload.validate(); try apply(payload)
            error = nil
            OperationLog.shared.write("ai_usage.browser_import_read", fields: ["browser": selected.browser.rawValue, "entries": payload.entries.count])
            return true
        } catch {
            self.error = mapped(error).localizedDescription
            OperationLog.shared.write("ai_usage.browser_import_failed", fields: ["browser": selected.browser.rawValue, "reason": mapped(error).rawValue])
            return false
        }
    }
}
struct BrowserLoginImportView: View {
    @StateObject private var model = BrowserLoginImportViewModel()
    @Environment(\.dismiss) private var dismiss
    let apply: (OpenAIBrowserStorage) throws -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MacoSheetHeader(title: "导入浏览器登录", symbol: "globe")
            Text(L10n.tr("选择已登录 OpenAI API 平台的浏览器资料。仅将 platform.openai.com 的本地存储导入 Maco，不访问密码库或 Cookie，不导入其他网站的数据。"))
                .font(.callout).foregroundStyle(.secondary)
            Text(L10n.tr("导入将替换 Maco 中 OpenAI 网页的本地存储；源浏览器保持原样。有效登录需由官方网页和余额接口继续验证。"))
                .font(.caption).foregroundStyle(.secondary)
            Table(model.profiles, selection: $model.selection) {
                TableColumn(L10n.tr("浏览器")) { Text($0.browser.name) }.width(95)
                TableColumn(L10n.tr("用户资料")) { Text($0.directory) }
                TableColumn(L10n.tr("状态")) { Text(L10n.tr($0.running ? "请先退出浏览器" : "可读取")) }.width(145)
            }.macoTable().frame(height: 210).disabled(model.busy)
            if model.selected?.running == true { Text(L10n.tr(BrowserStorageError.running.localizedDescription)).font(.caption).foregroundStyle(.orange) }
            if let error = model.error { Text(L10n.tr(error)).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                #if MACO_APP_STORE
                Button(L10n.tr("授权浏览器资料目录")) { Task { await model.authorizeBrowserDirectory() } }.disabled(model.busy)
                #endif
                Button(L10n.tr("重新检测")) { Task { await model.reload() } }.disabled(model.busy)
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(L10n.tr("取消")) { dismiss() }.disabled(model.busy).keyboardShortcut(.cancelAction)
                Button(L10n.tr("导入 OpenAI 本地存储")) {
                    Task { if await model.performImport(apply) { dismiss() } }
                }.disabled(model.busy || model.selected == nil || model.selected?.running == true).keyboardShortcut(.defaultAction)
            }
        }.macoSheet().frame(width: 680).task { await model.reload() }
    }
}
