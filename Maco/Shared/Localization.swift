import Foundation

/// Bundle-based localization is shared by the app and its widget. User data is never used as a key.
struct Localization {
    let bundle: Bundle
    let languageIdentifier: String

    init(languageIdentifier: String? = nil, bundle: Bundle = .main) {
        let language: String
        if let languageIdentifier {
            language = Bundle.preferredLocalizations(from: bundle.localizations, forPreferences: [languageIdentifier]).first
                ?? bundle.developmentLocalization ?? "en"
        } else {
            language = bundle.preferredLocalizations.first ?? bundle.developmentLocalization ?? "en"
        }
        self.languageIdentifier = language
        if let path = bundle.path(forResource: language, ofType: "lproj"), let localized = Bundle(path: path) {
            self.bundle = localized
        } else {
            self.bundle = bundle
        }
    }

    var locale: Locale {
        Locale(identifier: languageIdentifier + "_" + (Locale.current.region?.identifier ?? "US"))
    }

    func tr(_ key: String) -> String { bundle.localizedString(forKey: key, value: key, table: nil) }

    func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: tr(key), locale: locale, arguments: arguments)
    }

    func days(_ count: Int) -> String {
        String(format: tr("duration.days"), locale: locale, arguments: [count])
    }

    func date(_ date: Date, dateStyle: Date.FormatStyle.DateStyle = .abbreviated,
              timeStyle: Date.FormatStyle.TimeStyle = .shortened) -> String {
        date.formatted(Date.FormatStyle(date: dateStyle, time: timeStyle).locale(locale))
    }
}

enum L10n {
    static let current = Localization()
    static var languageIdentifier: String { current.languageIdentifier }
    static var locale: Locale { current.locale }
    static func tr(_ key: String) -> String { current.tr(key) }
    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: current.tr(key), locale: locale, arguments: arguments)
    }
    static func days(_ count: Int) -> String { current.days(count) }
    static func date(_ date: Date, dateStyle: Date.FormatStyle.DateStyle = .abbreviated,
                     timeStyle: Date.FormatStyle.TimeStyle = .shortened) -> String {
        current.date(date, dateStyle: dateStyle, timeStyle: timeStyle)
    }
}

enum AppLanguage: String, CaseIterable, Identifiable {
    case system, simplifiedChinese = "zh-Hans", english = "en"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return L10n.tr("跟随系统")
        case .simplifiedChinese: return "简体中文"
        case .english: return "English"
        }
    }

    static func selected(in defaults: UserDefaults = .standard,
                         domainName: String = Bundle.main.bundleIdentifier ?? "") -> Self {
        guard let languages = defaults.persistentDomain(forName: domainName)?["AppleLanguages"] as? [String],
              let first = languages.first else { return .system }
        return Self(rawValue: first) ?? .system
    }

    func apply(to defaults: UserDefaults = .standard) {
        if self == .system {
            defaults.removeObject(forKey: "AppleLanguages")
        } else {
            defaults.set([rawValue], forKey: "AppleLanguages")
        }
    }
}
