import Foundation
import XCTest
@testable import Maco

final class HongKongHolidayTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
        return calendar
    }
    private func metadata(_ year: Int, _ month: Int, _ day: Int, region: CalendarHolidayRegion = .hongKong,
                          cache: CalendarAlmanacCache = CalendarAlmanacCache(containerURL: nil)) throws -> CalendarDayMetadata {
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
        return CalendarAlmanac.metadata(for: date, calendar: calendar, region: region, cache: cache)
    }
    private func fixture() throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "hong-kong-public-holidays", withExtension: "json"))
        return try Data(contentsOf: url)
    }

    func testOfficialFeedMatchesAllBundledDaysAndNeverCreatesWorkdays() throws {
        let records = try HongKongHolidayFeed.decode(fixture(), now: Date())
        XCTAssertEqual(records.map(\.year), [2025, 2026, 2027])
        XCTAssertEqual(CalendarAlmanac.holidayYears(for: .hongKong), [2025, 2026, 2027])
        for record in records {
            let days = try XCTUnwrap(record.holidays)
            XCTAssertEqual(days.count, 17)
            for (key, day) in days {
                let parts = key.split(separator: "-").compactMap { Int($0) }
                XCTAssertEqual(day.kind, .rest)
                XCTAssertEqual(try metadata(parts[0], parts[1], parts[2]).schedule, day)
            }
        }
    }

    func testSubstituteHolidaysAndMainlandScheduleStaySeparate() throws {
        XCTAssertNil(try metadata(2026, 1, 4).schedule)
        XCTAssertEqual(try metadata(2026, 1, 4, region: .mainlandChina).schedule?.kind, .work)
        XCTAssertEqual(try metadata(2026, 4, 6).schedule?.name, "清明节翌日")
        XCTAssertEqual(try metadata(2026, 4, 7).schedule?.name, "复活节星期一翌日")
        XCTAssertEqual(try metadata(2026, 5, 25).schedule?.name, "佛诞翌日")
        XCTAssertEqual(try metadata(2026, 7, 1).schedule?.kind, .rest)
        XCTAssertNil(try metadata(2026, 7, 1, region: .mainlandChina).schedule)
        XCTAssertNil(try metadata(2026, 9, 25).schedule)
        XCTAssertEqual(try metadata(2026, 9, 26).schedule?.name, "中秋节翌日")
        XCTAssertEqual(try metadata(2027, 2, 9).schedule?.name, "农历年初四")
        XCTAssertEqual(try metadata(2027, 12, 27).schedule?.kind, .rest)
        XCTAssertNil(try metadata(2028, 7, 1).schedule)
    }

    func testHongKongOfficialNamesTakeSubtitlePriorityAndRespectSettings() throws {
        var settings = CalendarDecorationSettings()
        settings.holidayRegion = .hongKong
        let day = try metadata(2026, 4, 7)
        XCTAssertEqual(day.subtitle(settings: settings, localization: Localization(languageIdentifier: "zh-Hans")), "复活节星期一翌日")
        XCTAssertEqual(day.subtitle(settings: settings, localization: Localization(languageIdentifier: "en")), "Day Following Easter Monday")
        settings.highlightWeekends = false
        XCTAssertTrue(day.isDayOff(settings: settings))
        settings.showHolidays = false
        XCTAssertFalse(day.isDayOff(settings: settings))
        XCTAssertNotEqual(day.subtitle(settings: settings, localization: Localization(languageIdentifier: "zh-Hans")), "复活节星期一翌日")
    }

    func testOlderSettingsAndWidgetSnapshotsKeepDefaultsAndHongKongRoundTrips() throws {
        let legacy = Data(#"{"highlightWeekends":false,"showHolidays":true,"showLunarDates":false,"showSolarTerms":true}"#.utf8)
        let settings = try JSONDecoder().decode(CalendarDecorationSettings.self, from: legacy)
        XCTAssertEqual(settings.holidayRegion, .mainlandChina)
        XCTAssertFalse(settings.highlightWeekends)
        XCTAssertFalse(settings.showLunarDates)
        var hongKong = settings
        hongKong.holidayRegion = .hongKong
        XCTAssertEqual(try JSONDecoder().decode(CalendarDecorationSettings.self, from: JSONEncoder().encode(hongKong)), hongKong)
    }

    func testHongKongFetchIsSharedAcrossYearsAndExpiredCacheSurvivesFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = CalendarAlmanacCache(containerURL: directory)
        let data = try fixture()
        let counter = HongKongRequestCounter()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let mainland = CalendarAlmanacCache.Record(year: 2026, fetchedAt: now, source: "https://example.com/2026.json",
                                                   holidays: ["2026-01-04": .init(kind: .work, name: "元旦")])
        try cache.save(mainland, resource: .holidays)
        let updater = CalendarAlmanacUpdater(cache: cache) { url in
            guard url == HongKongHolidayFeed.url else { throw URLError(.notConnectedToInternet) }
            await counter.increment()
            try await Task.sleep(nanoseconds: 10_000_000)
            return data
        }
        async let first = updater.refresh(years: [2025, 2026, 2027], region: .hongKong, now: now)
        async let second = updater.refresh(years: [2026], region: .hongKong, now: now)
        _ = await (first, second)
        let count = await counter.count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(cache.years(for: .hongKongHolidays), [2025, 2026, 2027])
        XCTAssertEqual(cache.load(.holidays, year: 2026)?.holidays, mainland.holidays)
        let url = try XCTUnwrap(cache.fileURL(.hongKongHolidays, year: 2026))
        let saved = try Data(contentsOf: url)
        let offline = CalendarAlmanacUpdater(cache: cache) { _ in throw URLError(.timedOut) }
        let changed = await offline.refresh(years: [2026], region: .hongKong, now: now.addingTimeInterval(30 * 86400))
        XCTAssertFalse(changed)
        XCTAssertEqual(try Data(contentsOf: url), saved)
        XCTAssertEqual(try metadata(2026, 7, 1, cache: cache).schedule?.kind, .rest)
        _ = await updater.refresh(years: [2026], region: .hongKong, now: now.addingTimeInterval(100))
        let freshCount = await counter.count
        XCTAssertEqual(freshCount, 1)
    }

    func testMalformedIncompleteAndDuplicateOfficialFeedsAreRejected() throws {
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture()) as? [String: Any])
        let calendars = try XCTUnwrap(original["vcalendar"] as? [[String: Any]])
        let events = try XCTUnwrap(calendars[0]["vevent"] as? [[String: Any]])
        var wrongDate = events
        wrongDate[0]["dtstart"] = ["20250230", ["value": "DATE"]]
        var wrongEnd = events
        wrongEnd[0]["dtend"] = ["20250103", ["value": "DATE"]]
        for invalid in [Array(events.dropFirst()), events + [events[0]], wrongDate, wrongEnd] {
            let object: [String: Any] = ["vcalendar": [["calscale": "GREGORIAN", "vevent": invalid]]]
            XCTAssertThrowsError(try HongKongHolidayFeed.decode(JSONSerialization.data(withJSONObject: object), now: Date()))
        }
    }

    func testInvalidHongKongCacheCannotIntroduceMainlandWorkdays() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = CalendarAlmanacCache(containerURL: directory)
        var record = try XCTUnwrap(HongKongHolidayFeed.decode(fixture(), now: Date()).first(where: { $0.year == 2026 }))
        record.holidays?["2026-01-04"] = .init(kind: .work, name: "元旦")
        XCTAssertThrowsError(try cache.save(record, resource: .hongKongHolidays))
        try cache.save(record, resource: .holidays)
        XCTAssertNil(try metadata(2026, 1, 4, cache: cache).schedule)
        XCTAssertEqual(try metadata(2026, 7, 1, cache: cache).schedule?.name, "香港特别行政区成立纪念日")
    }
}

private actor HongKongRequestCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}
