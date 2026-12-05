import Foundation
import XCTest
@testable import Maco

final class LocalizationTests: XCTestCase {
    private var appBundle: Bundle { Bundle(for: AppDelegate.self) }

    func testBothLanguagesAndUnsupportedLanguageFallback() {
        let english = Localization(languageIdentifier: "en", bundle: appBundle)
        let chinese = Localization(languageIdentifier: "zh-Hans", bundle: appBundle)
        XCTAssertEqual(english.tr("日历设置"), "Calendar Settings")
        XCTAssertEqual(chinese.tr("日历设置"), "日历设置")
        XCTAssertEqual(english.format("网络：%@", "Wi-Fi"), "Network: Wi-Fi")
        XCTAssertEqual(chinese.format("网络：%@", "Wi-Fi"), "网络：Wi-Fi")
        XCTAssertEqual(Localization(languageIdentifier: "fr", bundle: appBundle).tr("日历"), "Calendar")
        XCTAssertEqual(english.tr("unknown.key"), "unknown.key")
    }

    func testDayCountUsesLanguagePluralRules() {
        let english = Localization(languageIdentifier: "en", bundle: appBundle)
        let chinese = Localization(languageIdentifier: "zh-Hans", bundle: appBundle)
        XCTAssertEqual(english.days(1), "1 day")
        XCTAssertEqual(english.days(3), "3 days")
        XCTAssertEqual(chinese.days(1), "1 天")
        XCTAssertEqual(chinese.days(3), "3 天")
    }

    func testTranslationCoverageAndFormatArgumentsMatch() throws {
        func strings(_ language: String) throws -> [String: String] {
            let path = try XCTUnwrap(appBundle.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: language))
            return try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: URL(fileURLWithPath: path)), format: nil) as? [String: String])
        }
        let english = try strings("en")
        let chinese = try strings("zh-Hans")
        XCTAssertGreaterThan(english.count, 290)
        XCTAssertEqual(Set(english.keys), Set(chinese.keys))
        let pattern = try NSRegularExpression(pattern: "%(@|[.0-9]*[df])")
        func arguments(_ text: String) -> [String] {
            pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range, in: text).map { String(text[$0]) }
            }
        }
        for (key, value) in english {
            XCTAssertFalse(value.isEmpty, key)
            XCTAssertEqual(arguments(key), arguments(value), key)
            XCTAssertEqual(arguments(key), arguments(try XCTUnwrap(chinese[key])), key)
        }
    }

    func testLanguageSelectionDoesNotChangeGlobalPreferencesOrOtherSettings() throws {
        let name = "MacoLocalizationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("user data", forKey: "existing-setting")
        XCTAssertEqual(AppLanguage.selected(in: defaults, domainName: name), .system)
        AppLanguage.english.apply(to: defaults)
        XCTAssertEqual(AppLanguage.selected(in: defaults, domainName: name), .english)
        XCTAssertEqual(defaults.persistentDomain(forName: name)?["AppleLanguages"] as? [String], ["en"])
        AppLanguage.simplifiedChinese.apply(to: defaults)
        XCTAssertEqual(AppLanguage.selected(in: defaults, domainName: name), .simplifiedChinese)
        AppLanguage.system.apply(to: defaults)
        XCTAssertEqual(AppLanguage.selected(in: defaults, domainName: name), .system)
        XCTAssertNil(defaults.persistentDomain(forName: name)?["AppleLanguages"])
        XCTAssertEqual(defaults.string(forKey: "existing-setting"), "user data")
    }

    func testPermissionPromptsAreLocalized() throws {
        for language in ["en", "zh-Hans"] {
            let path = try XCTUnwrap(appBundle.path(forResource: "InfoPlist", ofType: "strings", inDirectory: nil, forLocalization: language))
            let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: URL(fileURLWithPath: path)), format: nil) as? [String: String])
            for key in ["NSCalendarsUsageDescription", "NSCalendarsFullAccessUsageDescription", "NSRemindersUsageDescription", "NSRemindersFullAccessUsageDescription"] {
                XCTAssertFalse(try XCTUnwrap(info[key]).isEmpty)
            }
        }
    }
}

@MainActor
final class LocalizedTemplateTests: XCTestCase {
    func testEnglishAndLegacyVariablesCanBeMixedWithoutChangingUserText() throws {
        let name = "MacoTemplateLocalizationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = MonitorStore(defaults: defaults, startServices: false, notificationsEnabled: false, systemIntegrationEnabled: false)
        let target = MonitorTarget(name: "Server {{status}}", address: "example.com",
                                   messageTemplateOverride: "{{targetName}} | {{目标地址}} | {{status}} | {{延迟}} | {{unknown}}")
        XCTAssertEqual(store.renderTemplate(forTarget: target, status: "Online", latency: 42),
                       "Server {{status}} | example.com | Online | 42ms | {{unknown}}")
    }
}
