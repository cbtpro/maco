import SwiftUI

struct AIUsageDashboardView: View {
    @StateObject private var model: AIUsageViewModel
    @State private var editing: AIUsageKind?
    @Environment(\.openURL) private var openURL

    init(model: AIUsageViewModel? = nil) {
        _model = StateObject(wrappedValue: model ?? AIUsageViewModel.shared)
    }

    var body: some View {
        DebugComponentBoundary("AIUsageDashboardView") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L10n.tr("AI 额度与余额")).font(.title2.weight(.medium))
                    Spacer()
                    if model.refreshing { ProgressView().controlSize(.small) }
                    Button(L10n.tr("刷新额度")) { Task { await model.refresh(force: true) } }
                        .disabled(model.refreshing)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 20) { cards }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 20, alignment: .top)], spacing: 20) { cards }
                }
                if let error = model.storageError { Text(L10n.tr(error)).font(.caption).foregroundStyle(.orange) }
            }
            .task { await model.observe() }
            .sheet(item: $editing) { kind in settings(kind) }
        }
    }

    private var cards: some View {
        ForEach(AIUsageKind.allCases) { kind in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(kind.title).font(.headline)
                    Spacer(minLength: 4)
                    if kind == .openAIAPI { Text(L10n.tr("自动查询 · 实验性")).font(.caption).foregroundStyle(.secondary) }
                }
                content(kind)
                if let error = model.errors[kind] {
                    Text(L10n.tr(error)).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let snapshot = model.snapshots[kind] {
                    HStack(spacing: 4) {
                        Text(L10n.tr(model.cached.contains(kind) || model.errors[kind] != nil ? "缓存时间" : "更新时间"))
                        Text(snapshot.updatedAt, format: .dateTime.month().day().hour().minute())
                    }.font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                HStack {
                    Button(L10n.tr("官方页面")) { openURL(kind.website) }
                    Spacer()
                    if kind != .subscription {
                        Button(L10n.tr(kind == .openAIAPI && !model.hasOpenAISession ? "登录 OpenAI…" : "设置…")) {
                            if kind == .openAIAPI && !model.hasOpenAISession { OpenAILoginWindowCoordinator.shared.show(account: model) }
                            else { editing = kind }
                        }.disabled(model.saving)
                    }
                }.controlSize(.small)
            }
            .frame(minWidth: 245, maxWidth: .infinity, minHeight: 270, alignment: .topLeading)
            .macoCard()
        }
    }

    @ViewBuilder
    private func content(_ kind: AIUsageKind) -> some View {
        if let snapshot = model.snapshots[kind] {
            if kind == .subscription {
                Text(snapshot.planTitle).font(.title2.bold())
                if snapshot.available == false { Text(L10n.tr("订阅额度当前不可用")).font(.caption).foregroundStyle(.orange) }
                if snapshot.windows.isEmpty { Text(L10n.tr("服务未提供可显示的额度窗口。")).font(.caption).foregroundStyle(.secondary) }
                ForEach(snapshot.windows) { window in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(window.title).font(.caption)
                            Spacer()
                            Text(L10n.format("剩余 %.0f%%", window.remainingPercent)).font(.caption.bold()).monospacedDigit()
                        }
                        ProgressView(value: window.remainingPercent, total: 100)
                        Text(window.scope).font(.caption2).foregroundStyle(.secondary)
                        if let reset = window.resetsAt {
                            Text(L10n.format("重置：%@", L10n.date(reset, dateStyle: .abbreviated, timeStyle: .shortened)))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                ForEach(snapshot.balances) { balance in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(AIUsageDecoding.money(balance.total, currency: balance.currency)).font(.system(size: 32, weight: .regular, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                        if let granted = balance.granted {
                            Text(L10n.format("赠送余额：%@", AIUsageDecoding.money(granted, currency: balance.currency))).font(.caption)
                        }
                        if let paid = balance.toppedUp {
                            Text(L10n.format("充值余额：%@", AIUsageDecoding.money(paid, currency: balance.currency))).font(.caption)
                        }
                    }
                }
                if snapshot.available == false { Text(L10n.tr("余额不足或 API 当前不可用")).font(.caption).foregroundStyle(.orange) }
            }
        } else {
            Text(kind == .subscription && model.refreshing ? L10n.tr("读取中…") : "—").font(.title2.bold())
            if kind == .subscription { Text(L10n.tr("使用本机 Codex 的 ChatGPT 登录账号读取订阅档位与额度。")).font(.caption).foregroundStyle(.secondary) }
            if kind == .openAIAPI { Text(L10n.tr("在 Maco 中登录 OpenAI 后自动读取 API 剩余余额。")) .font(.caption).foregroundStyle(.secondary) }
            if kind == .deepSeek { Text(L10n.tr("配置 API Key 后读取官方余额，不发起模型调用。")).font(.caption).foregroundStyle(.secondary) }
        }
        if kind == .subscription {
            Text(L10n.tr("来源：本机 Codex；以账号实际返回的订阅窗口为准，与 API 余额分开。"))
                .font(.caption2).foregroundStyle(.secondary)
        } else if kind == .openAIAPI {
            Text(L10n.tr("来源：OpenAI 账单后台 credit_grants（非公开接口）。会话失效或接口变更时保留缓存并提示，不以费用推算余额。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if model.snapshots[kind] != nil {
            Text(L10n.tr("来源：DeepSeek 官方余额接口")).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func settings(_ kind: AIUsageKind) -> some View {
        AIUsageSettingsView(kind: kind, model: model)
    }
}

private struct AIUsageSettingsView: View {
    let kind: AIUsageKind
    @ObservedObject var model: AIUsageViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            MacoSheetHeader(title: kind.title, symbol: "key")
            if kind == .deepSeek {
                Text(L10n.tr("API Key 仅保存在本机钥匙串，并只发送到 api.deepseek.com。"))
                    .font(.callout).foregroundStyle(.secondary)
                SecureField(model.hasDeepSeekKey ? L10n.tr("已保存，输入新密钥以替换") : "DeepSeek API Key", text: $key)
                    .textFieldStyle(.roundedBorder)
            } else {
                Text(L10n.tr("已连接 OpenAI。登录失效时，可在 Maco 内重新登录，无需复制会话。"))
                    .font(.callout).foregroundStyle(.secondary)
                if let organization = model.credentials.openAIOrganization {
                    Text(L10n.format("账单组织：%@", organization)).font(.caption).foregroundStyle(.secondary)
                }
                Button(L10n.tr("重新登录 OpenAI…")) {
                    dismiss()
                    OpenAILoginWindowCoordinator.shared.show(account: model)
                }.disabled(model.saving)
                Button(L10n.tr("切换 OpenAI 账号…")) {
                    dismiss()
                    OpenAILoginWindowCoordinator.shared.show(account: model, switchAccount: true)
                }.disabled(model.saving)
            }
            if model.credentials.contains(kind) {
                Button(L10n.tr("移除本机凭据"), role: .destructive) {
                    Task {
                        do {
                            if kind == .openAIAPI, !OpenAILoginWindowCoordinator.shared.prepareDisconnect() { throw AIUsageError.busy }
                            try await model.disconnect(kind); dismiss()
                        } catch { self.error = L10n.tr(error.localizedDescription) }
                    }
                }.disabled(model.saving)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                if model.saving { ProgressView().controlSize(.small) }
                Spacer()
                Button(L10n.tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.saving)
                if kind == .deepSeek { Button(L10n.tr("保存")) {
                    Task {
                        do {
                            try await model.configure(kind, token: key)
                            dismiss()
                            await model.refresh(force: true)
                        } catch { self.error = L10n.tr(error.localizedDescription) }
                    }
                }.keyboardShortcut(.defaultAction).disabled(model.saving || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }
        }.macoSheet().frame(width: 520)

    }
}
