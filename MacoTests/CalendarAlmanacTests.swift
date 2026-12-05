import Foundation
import XCTest
@testable import Maco

final class CalendarAlmanacTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        calendar.locale = Locale(identifier: "zh_CN")
        return calendar
    }
    private func date(_ year: Int, _ month: Int, _ day: Int, calendar: Calendar? = nil) throws -> Date {
        try XCTUnwrap((calendar ?? self.calendar).date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
    }
    private func info(_ year: Int, _ month: Int, _ day: Int) throws -> CalendarDayMetadata {
        CalendarAlmanac.metadata(for: try date(year, month, day), calendar: calendar)
    }

    func testOfficialMakeUpWorkdayOverridesWeekendAndIsNotAHoliday() throws {
        let workday = try info(2026, 1, 4)
        XCTAssertTrue(workday.isWeekend)
        XCTAssertEqual(workday.schedule?.kind, .work)
        XCTAssertFalse(workday.isDayOff(settings: CalendarDecorationSettings()))
        let holiday = try info(2026, 1, 3)
        XCTAssertEqual(holiday.schedule?.kind, .rest)
        XCTAssertTrue(holiday.isDayOff(settings: CalendarDecorationSettings()))
        let weekend = try info(2026, 12, 5)
        XCTAssertNil(weekend.schedule)
        XCTAssertTrue(weekend.isDayOff(settings: CalendarDecorationSettings()))
    }

    func testCrossYearHolidayCellsAndThe2027Schedule() throws {
        for day in 1...3 { XCTAssertEqual(try info(2027, 1, day).schedule?.kind, .rest) }
        XCTAssertNil(try info(2027, 1, 4).schedule)
        XCTAssertEqual(try info(2027, 1, 31).schedule?.kind, .work)
        XCTAssertEqual(try info(2027, 2, 14).schedule?.kind, .work)
        XCTAssertEqual(try info(2027, 6, 9).schedule?.kind, .rest)
        XCTAssertNil(try info(2027, 6, 10).schedule)
    }

    func testLunarNewYearEveHandlesTwentyNineDayMonth() throws {
        XCTAssertTrue(try info(2026, 2, 16).festivals.contains("除夕"))
        XCTAssertEqual(try info(2026, 2, 16).lunarDay, 29)
        let newYear = try info(2026, 2, 17)
        XCTAssertEqual(newYear.lunarMonth, 1)
        XCTAssertEqual(newYear.lunarDay, 1)
        XCTAssertTrue(newYear.festivals.contains("春节"))
        XCTAssertTrue(try info(2027, 2, 5).festivals.contains("除夕"))
    }

    func testLeapMonthDoesNotRepeatTraditionalFestival() throws {
        let leap = try info(2025, 7, 25)
        XCTAssertTrue(leap.isLeapMonth)
        XCTAssertEqual(leap.lunarMonth, 6)
        XCTAssertEqual(leap.lunarDay, 1)
        XCTAssertTrue(leap.festivals.isEmpty)
        let zh = Localization(languageIdentifier: "zh-Hans")
        XCTAssertEqual(leap.lunarShort(localization: zh), "闰六月")
    }

    func testSolarTermsAndFestivalsHaveDifferentDatesAndPriority() throws {
        XCTAssertNil(try info(2026, 12, 6).solarTerm)
        XCTAssertEqual(try info(2026, 12, 7).solarTerm, "大雪")
        XCTAssertEqual(try info(2026, 12, 22).solarTerm, "冬至")
        let qingming = try info(2026, 4, 5)
        XCTAssertEqual(qingming.solarTerm, "清明")
        XCTAssertTrue(qingming.festivals.contains("清明节"))
        XCTAssertEqual(try info(2026, 4, 4).schedule?.kind, .rest)
        XCTAssertNil(try info(2026, 4, 4).solarTerm)
        XCTAssertEqual(try info(2020, 10, 1).festivals, ["国庆节", "中秋节"])
    }

    func testCellCivilDateIsStableAcrossTimezones() throws {
        var losAngeles = calendar
        losAngeles.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let local = CalendarAlmanac.metadata(for: try date(2026, 12, 7, calendar: losAngeles), calendar: losAngeles)
        let china = try info(2026, 12, 7)
        XCTAssertEqual(local.solarTerm, china.solarTerm)
        XCTAssertEqual(local.lunarDay, china.lunarDay)
        XCTAssertEqual(local.lunarMonth, china.lunarMonth)
    }

    func testUnlistedYearsNeverInventOfficialRestOrMakeUpDays() throws {
        XCTAssertEqual(CalendarAlmanac.holidayYears, [2025, 2026, 2027])
        let newYear = try info(2028, 1, 1)
        XCTAssertTrue(newYear.festivals.contains("元旦"))
        XCTAssertNil(newYear.schedule)
        XCTAssertNil(try info(2028, 1, 2).schedule)
        XCTAssertNil(try info(2028, 1, 3).schedule)
    }

    func testDecorationSettingsAndBothLanguages() throws {
        let zh = Localization(languageIdentifier: "zh-Hans")
        let en = Localization(languageIdentifier: "en")
        let metadata = try info(2026, 12, 7)
        var settings = CalendarDecorationSettings()
        XCTAssertEqual(metadata.subtitle(settings: settings, localization: zh), "大雪")
        XCTAssertEqual(metadata.subtitle(settings: settings, localization: en), "Major Snow")
        settings.showSolarTerms = false
        XCTAssertEqual(metadata.subtitle(settings: settings, localization: en), "10/29")
        settings.showLunarDates = false
        settings.showHolidays = false
        settings.highlightWeekends = false
        XCTAssertEqual(metadata.subtitle(settings: settings, localization: en), "")
        XCTAssertEqual(metadata.details(settings: settings, localization: en), "")
        XCTAssertFalse(try info(2026, 12, 5).isDayOff(settings: settings))
    }

    func testBundledSolarTableHas24ValidDistinctDatesForEverySupportedYear() throws {
        XCTAssertEqual(CalendarAlmanac.solarYears, Array(1901...2100))
        let url = try XCTUnwrap(Bundle(for: AppDelegate.self).url(forResource: "solar-terms", withExtension: "json"))
        let years = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: url))
        for (year, dates) in years {
            XCTAssertEqual(dates.count, 24, year)
            XCTAssertEqual(Set(dates).count, 24, year)
            for (index, value) in dates.enumerated() {
                let pieces = value.split(separator: "-").compactMap { Int($0) }
                XCTAssertEqual(pieces.count, 2, year)
                XCTAssertEqual(pieces.first, index / 2 + 1, year)
                XCTAssertTrue((1...31).contains(pieces.last ?? 0), year)
            }
        }
    }
}
