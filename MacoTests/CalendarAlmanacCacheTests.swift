import Foundation
import XCTest
@testable import Maco

final class CalendarAlmanacCacheTests: XCTestCase {
    private var directory: URL!
    private var cache: CalendarAlmanacCache!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        cache = CalendarAlmanacCache(containerURL: directory)
    }
    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    private func holiday(_ name: String = "元旦", fetchedAt: Date? = nil) -> CalendarAlmanacCache.Record {
        .init(year: 2026, fetchedAt: fetchedAt ?? now, source: "https://example.com/2026.json",
              holidays: ["2026-01-01": HolidayScheduleDay(kind: .rest, name: name)])
    }
    private var holidayData: Data {
        Data(#"{"year":2026,"papers":["https://www.gov.cn/notice"],"days":[{"name":"元旦","date":"2026-01-01","isOffDay":true},{"name":"元旦","date":"2026-01-04","isOffDay":false}]}"#.utf8)
    }
    private func solarData() throws -> Data {
        let url = try XCTUnwrap(Bundle(for: AppDelegate.self).url(forResource: "solar-terms", withExtension: "json"))
        let years = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: url))
        let names = "小寒 大寒 立春 雨水 驚蟄 春分 清明 穀雨 立夏 小滿 芒種 夏至 小暑 大暑 立秋 處暑 白露 秋分 寒露 霜降 立冬 小雪 大雪 冬至".split(separator: " ")
        return Data(try XCTUnwrap(years["2026"]).enumerated().map { index, value in
            let parts = value.split(separator: "-").map { Int($0)! }
            return "2026年\(parts[0])月\(parts[1])日    初一    星期一    \(names[index])"
        }.joined(separator: "\n").utf8)
    }

    func testSuccessfulRequestsPersistBothResourcesAndSurviveRestart() async throws {
        let solar = try solarData(), holidays = holidayData
        let updater = CalendarAlmanacUpdater(cache: cache) { url in url.pathExtension == "json" ? holidays : solar }
        let changed = await updater.refresh(years: [2026], now: now)
        XCTAssertTrue(changed)
        let reopened = CalendarAlmanacCache(containerURL: directory)
        XCTAssertEqual(reopened.load(.holidays, year: 2026)?.holidays?["2026-01-04"]?.kind, .work)
        XCTAssertEqual(reopened.load(.solarTerms, year: 2026)?.solarTerms?.count, 24)
        XCTAssertEqual(reopened.years(for: .holidays), [2026])
    }

    func testFailedRequestRetainsExpiredCacheAndMetadataUsesIt() async throws {
        try cache.save(holiday("缓存节日", fetchedAt: now.addingTimeInterval(-30 * 86400)), resource: .holidays)
        let url = try XCTUnwrap(cache.fileURL(.holidays, year: 2026))
        let before = try Data(contentsOf: url)
        let updater = CalendarAlmanacUpdater(cache: cache) { _ in throw URLError(.notConnectedToInternet) }
        let changed = await updater.refresh(years: [2026], now: now)
        XCTAssertFalse(changed)
        XCTAssertEqual(try Data(contentsOf: url), before)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 1)))
        XCTAssertEqual(CalendarAlmanac.metadata(for: day, calendar: calendar, cache: cache).schedule?.name, "缓存节日")
    }

    func testInvalidOrTruncatedResponseCannotOverwriteCacheAndOtherResourceCanSucceed() async throws {
        try cache.save(holiday(fetchedAt: now.addingTimeInterval(-30 * 86400)), resource: .holidays)
        let solar = try solarData()
        let updater = CalendarAlmanacUpdater(cache: cache) { url in url.pathExtension == "json" ? Data("{broken".utf8) : solar }
        let changed = await updater.refresh(years: [2026], now: now)
        XCTAssertTrue(changed)
        XCTAssertEqual(cache.load(.holidays, year: 2026)?.fetchedAt, now.addingTimeInterval(-30 * 86400))
        XCTAssertEqual(cache.load(.solarTerms, year: 2026)?.fetchedAt, now)
    }

    func testFreshCacheAvoidsNetworkAndConcurrentRefreshesAreDeduplicated() async throws {
        let counter = RequestCounter()
        let holidays = holidayData, solar = try solarData()
        let updater = CalendarAlmanacUpdater(cache: cache) { url in
            await counter.increment()
            try await Task.sleep(nanoseconds: 20_000_000)
            return url.pathExtension == "json" ? holidays : solar
        }
        async let first = updater.refresh(years: [2026], now: now)
        async let second = updater.refresh(years: [2026], now: now)
        _ = await (first, second)
        let count = await counter.count
        XCTAssertEqual(count, 2)
        let changed = await updater.refresh(years: [2026], now: now.addingTimeInterval(100))
        XCTAssertFalse(changed)
        let after = await counter.count
        XCTAssertEqual(after, 2)
    }

    func testFailuresAreThrottledThenRetried() async {
        let counter = RequestCounter()
        let updater = CalendarAlmanacUpdater(cache: cache) { _ in
            await counter.increment()
            throw URLError(.timedOut)
        }
        _ = await updater.refresh(years: [2026], now: now)
        _ = await updater.refresh(years: [2026], now: now.addingTimeInterval(30))
        let count = await counter.count
        XCTAssertEqual(count, 2)
        _ = await updater.refresh(years: [2026], now: now.addingTimeInterval(CalendarAlmanacUpdater.retryDelay + 1))
        let retried = await counter.count
        XCTAssertEqual(retried, 4)
    }

    func testCorruptCacheFallsBackToBundledDataAndCanRecover() throws {
        try cache.save(holiday("旧数据"), resource: .holidays)
        XCTAssertEqual(cache.load(.holidays, year: 2026)?.holidays?["2026-01-01"]?.name, "旧数据")
        let url = try XCTUnwrap(cache.fileURL(.holidays, year: 2026))
        try Data("broken".utf8).write(to: url, options: .atomic)
        XCTAssertNil(cache.load(.holidays, year: 2026))
        let calendar = Calendar(identifier: .gregorian)
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 1)))
        XCTAssertEqual(CalendarAlmanac.metadata(for: day, calendar: calendar, cache: cache).schedule?.name, "元旦")
        try cache.save(holiday("恢复数据"), resource: .holidays)
        XCTAssertEqual(cache.load(.holidays, year: 2026)?.holidays?["2026-01-01"]?.name, "恢复数据")
    }

    func testParserRejectsWrongYearDuplicateDatesImpossibleDatesAndIncompleteSolarTerms() throws {
        for invalid in [
            String(decoding: holidayData, as: UTF8.self).replacingOccurrences(of: "2026", with: "2025"),
            String(decoding: holidayData, as: UTF8.self).replacingOccurrences(of: "2026-01-04", with: "2026-01-01"),
            String(decoding: holidayData, as: UTF8.self).replacingOccurrences(of: "2026-01-04", with: "2026-02-30"),
            "{\"year\":2026,\"papers\":[],\"days\":[]}"
        ] {
            XCTAssertThrowsError(try CalendarAlmanacUpdater.decode(Data(invalid.utf8), resource: .holidays, year: 2026, now: now))
        }
        let solar = try solarData()
        let incomplete = String(decoding: solar, as: UTF8.self).split(separator: "\n").dropLast().joined(separator: "\n")
        XCTAssertThrowsError(try CalendarAlmanacUpdater.decode(Data(incomplete.utf8), resource: .solarTerms, year: 2026, now: now))
    }

    func testSeparateReadersNoticeAtomicUpdatesAndMissingStorageIsSafe() throws {
        let widgetReader = CalendarAlmanacCache(containerURL: directory)
        try cache.save(holiday("第一版"), resource: .holidays)
        XCTAssertEqual(widgetReader.load(.holidays, year: 2026)?.holidays?["2026-01-01"]?.name, "第一版")
        try cache.save(holiday("第二版更新"), resource: .holidays)
        XCTAssertEqual(widgetReader.load(.holidays, year: 2026)?.holidays?["2026-01-01"]?.name, "第二版更新")
        let missing = CalendarAlmanacCache(containerURL: nil)
        XCTAssertNil(missing.load(.holidays, year: 2026))
        XCTAssertThrowsError(try missing.save(holiday(), resource: .holidays))
    }
}

private actor RequestCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}
