import Foundation

enum AIUsageKind: String, CaseIterable, Codable, Identifiable {
    case subscription, openAIAPI, deepSeek
    var id: String { rawValue }
    var title: String {
        switch self {
        case .subscription: return L10n.tr("ChatGPT 订阅额度")
        case .openAIAPI: return L10n.tr("OpenAI API 额度")
        case .deepSeek: return L10n.tr("DeepSeek 余额")
        }
    }
    var website: URL {
        switch self {
        case .subscription: return URL(string: "https://chatgpt.com/codex/settings/usage")!
        case .openAIAPI: return URL(string: "https://platform.openai.com/settings/organization/billing/overview")!
        case .deepSeek: return URL(string: "https://platform.deepseek.com/usage")!
        }
    }
}

struct AIQuotaWindow: Codable, Equatable, Identifiable {
    let id: String
    let scope: String
    let durationMinutes: Int?
    let usedPercent: Double
    let resetsAt: Date?
    var remainingPercent: Double { max(0, min(100, 100 - usedPercent)) }
    var title: String {
        guard let minutes = durationMinutes, minutes > 0 else { return scope }
        if minutes % 1440 == 0 { return L10n.format("%d 天窗口", minutes / 1440) }
        if minutes % 60 == 0 { return L10n.format("%d 小时窗口", minutes / 60) }
        return L10n.format("%d 分钟窗口", minutes)
    }
}

struct AIBalance: Codable, Equatable, Identifiable {
    let currency: String
    let total: Decimal
    var granted: Decimal? = nil
    var toppedUp: Decimal? = nil
    var id: String { currency }
}

struct AIUsageSnapshot: Codable, Equatable {
    let kind: AIUsageKind
    var updatedAt: Date
    var plan: String? = nil
    var windows: [AIQuotaWindow] = []
    var balances: [AIBalance] = []
    var available: Bool? = nil
    var manual = false

    var planTitle: String {
        switch plan {
        case "free": return "Free"
        case "go": return "Go"
        case "plus": return "Plus"
        case "pro": return "Pro"
        case "prolite": return "Pro Lite"
        case "promax": return "Pro Max"
        case "team": return "Team"
        case "business", "self_serve_business_prolite", "self_serve_business_usage_based": return "Business"
        case "enterprise", "ent26", "enterprise_cbp_automation", "enterprise_cbp_usage_based": return "Enterprise"
        case "edu", "edu_plus", "edu_pro": return "Edu"
        default: return plan.map { String($0.prefix(60)) } ?? L10n.tr("订阅档位未提供")
        }
    }
}

enum AIUsageError: String, Codable, LocalizedError {
    case missingKey, invalidData, unauthorized, rateLimited, network, keychain, cliMissing, cliUnavailable, timeout, cacheWrite, invalidAmount, missingSession, sessionExpired, unsupportedBilling, busy
    var errorDescription: String? {
        switch self {
        case .missingSession: return "请先在 Maco 中登录 OpenAI，以自动读取 API 余额。"
        case .sessionExpired: return "OpenAI 登录已失效或没有账单访问权限，请重新登录并确认组织。"
        case .unsupportedBilling: return "OpenAI 账单接口不可用或已变更，已保留上次成功的余额。"
        case .busy: return "该额度正在查询，请稍后刷新或保存设置。"
        case .invalidAmount: return "请输入有效的美元金额，记录时间不能晚于当前时间。"
        case .missingKey: return "请先配置 DeepSeek API Key。"
        case .invalidData: return "服务返回的额度数据格式无法识别。"
        case .unauthorized: return "密钥无效或没有余额读取权限，请检查设置。"
        case .rateLimited: return "查询过于频繁，请稍后刷新。"
        case .network: return "额度查询失败，请检查网络后重试。"
        case .keychain: return "无法读写钥匙串，设置尚未保存。"
        case .cliMissing: return "未找到 Codex CLI，请先安装并使用 ChatGPT 账号登录。"
        case .cliUnavailable: return "无法读取订阅额度，请确认本机 Codex 已使用 ChatGPT 账号登录。"
        case .timeout: return "订阅额度查询超时，请稍后刷新。"
        case .cacheWrite: return "额度记录无法保存，原文件已保留，请检查应用数据目录。"
        }
    }
}

enum AIUsageDecoding {
    static func subscription(_ data: Data, now: Date = Date()) throws -> AIUsageSnapshot {
        struct Window: Decodable { let usedPercent: Double; let windowDurationMins: Int?; let resetsAt: Double? }
        struct Bucket: Decodable {
            let planType: String?; let limitId: String?; let limitName: String?; let primary: Window?; let secondary: Window?
        }
        struct Response: Decodable {
            let rateLimits: Bucket; let rateLimitsByLimitId: [String: Bucket]?; let ordinaryUsageAllowed: Bool?
        }
        guard let value = try? JSONDecoder().decode(Response.self, from: data) else { throw AIUsageError.invalidData }
        let buckets = value.rateLimitsByLimitId.flatMap { $0.isEmpty ? nil : $0 } ?? [value.rateLimits.limitId ?? "codex": value.rateLimits]
        var windows: [AIQuotaWindow] = []
        for (id, bucket) in buckets.sorted(by: { $0.key < $1.key }).prefix(12) {
            for (name, window) in [("primary", bucket.primary), ("secondary", bucket.secondary)] {
                guard let window else { continue }
                guard window.usedPercent.isFinite, window.usedPercent >= 0 else { throw AIUsageError.invalidData }
                windows.append(.init(id: id + "." + name, scope: String((bucket.limitName ?? id).prefix(80)),
                                     durationMinutes: window.windowDurationMins, usedPercent: window.usedPercent,
                                     resetsAt: window.resetsAt.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }))
            }
        }
        return .init(kind: .subscription, updatedAt: now, plan: value.rateLimits.planType ?? buckets.values.compactMap(\.planType).first,
                     windows: windows, available: value.ordinaryUsageAllowed)
    }

    static func openAI(_ data: Data, now: Date = Date()) throws -> AIUsageSnapshot {
        // Decode Decimal directly: do not round currency through a binary Double or treat costs as balance.
        struct Response: Decodable { let total_available: Decimal }
        guard let value = try? JSONDecoder().decode(Response.self, from: data), !value.total_available.isNaN else {
            throw AIUsageError.invalidData
        }
        return .init(kind: .openAIAPI, updatedAt: now, balances: [.init(currency: "USD", total: value.total_available)])
    }

    static func deepSeek(_ data: Data, now: Date = Date()) throws -> AIUsageSnapshot {
        struct Balance: Decodable { let currency: String; let total_balance: String; let granted_balance: String; let topped_up_balance: String }
        struct Response: Decodable { let is_available: Bool; let balance_infos: [Balance] }
        guard let value = try? JSONDecoder().decode(Response.self, from: data) else { throw AIUsageError.invalidData }
        guard !value.balance_infos.isEmpty, value.balance_infos.count <= 8,
              Set(value.balance_infos.map(\.currency)).count == value.balance_infos.count else { throw AIUsageError.invalidData }
        let balances = try value.balance_infos.map { row -> AIBalance in
            guard ["CNY", "USD"].contains(row.currency), let total = decimal(row.total_balance),
                  let granted = decimal(row.granted_balance), let toppedUp = decimal(row.topped_up_balance) else { throw AIUsageError.invalidData }
            return .init(currency: row.currency, total: total, granted: granted, toppedUp: toppedUp)
        }
        return .init(kind: .deepSeek, updatedAt: now, balances: balances, available: value.is_available)
    }

    static func decimal(_ text: String) -> Decimal? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"^-?\d+(\.\d+)?$"#, options: .regularExpression) != nil,
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN else { return nil }
        return value
    }

    static func money(_ amount: Decimal, currency: String) -> String {
        let formatter = NumberFormatter(); formatter.numberStyle = .currency
        formatter.locale = L10n.locale; formatter.currencyCode = currency
        formatter.minimumFractionDigits = 2; formatter.maximumFractionDigits = 4
        return formatter.string(from: NSDecimalNumber(decimal: amount)) ?? NSDecimalNumber(decimal: amount).stringValue + " " + currency
    }
}

struct AIUsageCredentialStatus: Codable, Equatable {
    var openAIConfigured = false
    var deepSeekConfigured = false
    var openAIOrganization: String? = nil
    func contains(_ kind: AIUsageKind) -> Bool {
        switch kind {
        case .subscription: return true
        case .openAIAPI: return openAIConfigured
        case .deepSeek: return deepSeekConfigured
        }
    }
}

struct AIUsageCredential: Codable, Equatable {
    let token: String
    var organization: String? = nil
    var revision = UUID().uuidString
    func validate(for kind: AIUsageKind) throws {
        guard !token.isEmpty, token.utf8.count <= 4096,
              token.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil else { throw AIUsageError.invalidData }
        if kind == .openAIAPI {
            guard token.hasPrefix("sess-"), token.count > 5 else { throw AIUsageError.missingSession }
            if let organization, !organization.isEmpty {
                guard organization.count <= 128, organization.range(of: #"^org-[A-Za-z0-9]+$"#, options: .regularExpression) != nil else { throw AIUsageError.invalidData }
            }
        } else if kind != .deepSeek { throw AIUsageError.invalidData }
    }
}

struct AIUsageConfiguration: Codable {
    let kind: AIUsageKind
    let credential: AIUsageCredential
}

struct AIUsageRecord: Codable, Equatable {
    let kind: AIUsageKind
    var attemptedAt: Date
    var snapshot: AIUsageSnapshot?
    var error: AIUsageError?
    var credentialRevision: String? = nil
}
