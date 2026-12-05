import Foundation

/// Each resource/year is replaced independently, so a failed update never removes good data.
final class CalendarAlmanacCache {
    enum Resource: String, Codable, CaseIterable { case holidays, hongKongHolidays, solarTerms }
    struct Record: Codable {
        let year: Int
        let fetchedAt: Date
        let source: String
        var holidays: [String: HolidayScheduleDay]?
        var solarTerms: [String]?

        func isValid(for resource: Resource, year: Int) -> Bool {
            guard self.year == year, (1901...2100).contains(year), fetchedAt.timeIntervalSince1970.isFinite,
                  URL(string: source)?.scheme == "https" else { return false }
            switch resource {
            case .holidays, .hongKongHolidays:
                guard let holidays, !holidays.isEmpty, holidays.count <= 100, solarTerms == nil else { return false }
                guard resource != .hongKongHolidays || (17...30).contains(holidays.count) else { return false }
                return holidays.allSatisfy { key, value in
                    CalendarAlmanacCache.validDate(key, year: year) && !value.name.isEmpty && value.name.count <= 40 && (resource != .hongKongHolidays || value.kind == .rest)
                }
            case .solarTerms:
                guard let solarTerms, solarTerms.count == 24, Set(solarTerms).count == 24, holidays == nil else { return false }
                return solarTerms.enumerated().allSatisfy { index, value in
                    value.hasPrefix(String(format: "%02d-", index / 2 + 1)) &&
                    CalendarAlmanacCache.validDate("\(year)-\(value)", year: year)
                }
            }
        }
    }

    static let shared = CalendarAlmanacCache()
    private let directory: URL?
    private let lock = NSLock()
    private struct MemoryEntry {
        let modified: Date
        let size: Int
        let record: Record
    }
    private var memory: [URL: MemoryEntry] = [:]

    init(containerURL: URL? = CalendarWidgetStore.sharedContainerURL) {
        directory = containerURL?.appendingPathComponent("calendar-almanac", isDirectory: true)
    }

    func fileURL(_ resource: Resource, year: Int) -> URL? {
        directory?.appendingPathComponent("\(resource.rawValue)-\(year).json")
    }

    func load(_ resource: Resource, year: Int) -> Record? {
        guard let url = fileURL(resource, year: year) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? Int, size <= 256_000 else {
            memory[url] = nil
            return nil
        }
        if let entry = memory[url], entry.modified == modified, entry.size == size { return entry.record }
        guard let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(Record.self, from: data), record.isValid(for: resource, year: year) else {
            memory[url] = nil
            return nil
        }
        memory[url] = MemoryEntry(modified: modified, size: size, record: record)
        return record
    }

    func save(_ record: Record, resource: Resource) throws {
        guard record.isValid(for: resource, year: record.year), let url = fileURL(resource, year: record.year) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let data = try JSONEncoder().encode(record)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Atomic replacement also protects readers in the widget extension from partial files.
        try data.write(to: url, options: .atomic)
    }

    func years(for resource: Resource) -> [Int] {
        guard let directory, let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }
        return urls.compactMap { url in
            let stem = url.deletingPathExtension().lastPathComponent
            guard stem.hasPrefix(resource.rawValue + "-"), let year = Int(stem.dropFirst(resource.rawValue.count + 1)),
                  load(resource, year: year) != nil else { return nil }
            return year
        }.sorted()
    }

    static func validDate(_ value: String, year: Int) -> Bool {
        let pieces = value.split(separator: "-").compactMap { Int($0) }
        guard pieces.count == 3, pieces[0] == year,
              value == String(format: "%04d-%02d-%02d", pieces[0], pieces[1], pieces[2]) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(year: year, month: pieces[1], day: pieces[2])
        guard let date = calendar.date(from: components) else { return false }
        return calendar.dateComponents([.year, .month, .day], from: date) == components
    }
}

/// Cache-first reads are synchronous. Network refreshes happen separately and never clear the cache.
actor CalendarAlmanacUpdater {
    typealias Fetch = (URL) async throws -> Data
    static let shared = CalendarAlmanacUpdater()
    static let changed = Notification.Name("CalendarAlmanacChanged")
    private let cache: CalendarAlmanacCache
    private let fetch: Fetch
    private var inFlight = Set<String>()
    private var lastAttempt: [String: Date] = [:]
    static let freshness: TimeInterval = 7 * 86400
    static let retryDelay: TimeInterval = 15 * 60

    init(cache: CalendarAlmanacCache = .shared, fetch: @escaping Fetch = CalendarAlmanacUpdater.download) {
        self.cache = cache
        self.fetch = fetch
    }

    func refresh(years: Set<Int>, region: CalendarHolidayRegion = .mainlandChina, now: Date = Date()) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            if region == .hongKong {
                group.addTask { await self.refreshHongKong(years: years, now: now) }
            }
            for year in years.sorted() where (1901...2100).contains(year) {
                for resource in [region.resource, .solarTerms] where resource != .hongKongHolidays {
                    group.addTask { await self.refresh(resource, year: year, now: now) }
                }
            }
            var changed = false
            for await result in group { changed = result || changed }
            return changed
        }
    }

    private func refreshHongKong(years: Set<Int>, now: Date) async -> Bool {
        let years = years.filter { (1901...2100).contains($0) }
        guard !years.isEmpty, !years.allSatisfy({ year in
            guard let record = cache.load(.hongKongHolidays, year: year) else { return false }
            let age = now.timeIntervalSince(record.fetchedAt)
            return age >= 0 && age < Self.freshness
        }) else { return false }
        let key = "hongKongFeed"
        guard !inFlight.contains(key) else { return false }
        if let attempted = lastAttempt[key], now.timeIntervalSince(attempted) < Self.retryDelay { return false }
        inFlight.insert(key)
        lastAttempt[key] = now
        defer { inFlight.remove(key) }
        do {
            let data = try await fetch(Self.url(.hongKongHolidays, year: 0))
            try Task.checkCancellation()
            // The official feed contains multiple years. Fetch once, preserve every published year.
            let records = try HongKongHolidayFeed.decode(data, now: now)
            var changed = false
            for record in records {
                do { try cache.save(record, resource: .hongKongHolidays); changed = true }
                catch { /* Keep this year's old cache if writing fails. */ }
            }
            return changed
        } catch { return false }
    }

    private func refresh(_ resource: CalendarAlmanacCache.Resource, year: Int, now: Date) async -> Bool {
        let key = "\(resource.rawValue)-\(year)"
        if let record = cache.load(resource, year: year), now.timeIntervalSince(record.fetchedAt) >= 0,
           now.timeIntervalSince(record.fetchedAt) < Self.freshness { return false }
        guard !inFlight.contains(key) else { return false }
        if let attempted = lastAttempt[key], now.timeIntervalSince(attempted) < Self.retryDelay { return false }
        inFlight.insert(key)
        lastAttempt[key] = now
        defer { inFlight.remove(key) }
        let url = Self.url(resource, year: year)
        do {
            let data = try await fetch(url)
            try Task.checkCancellation()
            let record = try Self.decode(data, resource: resource, year: year, now: now)
            try cache.save(record, resource: resource)
            return true
        } catch {
            // Including HTTP errors, invalid payloads and disk errors: keep the previous record untouched.
            return false
        }
    }

    static func url(_ resource: CalendarAlmanacCache.Resource, year: Int) -> URL {
        switch resource {
        case .holidays: return URL(string: "https://raw.githubusercontent.com/NateScarlet/holiday-cn/master/\(year).json")!
        case .hongKongHolidays: return HongKongHolidayFeed.url
        case .solarTerms: return URL(string: "https://www.hko.gov.hk/tc/gts/time/calendar/text/files/T\(year)c.txt")!
        }
    }

    static func download(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("Maco/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= 256_000 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    static func decode(_ data: Data, resource: CalendarAlmanacCache.Resource, year: Int, now: Date) throws -> CalendarAlmanacCache.Record {
        guard data.count <= 256_000 else { throw URLError(.cannotParseResponse) }
        var record = CalendarAlmanacCache.Record(year: year, fetchedAt: now, source: url(resource, year: year).absoluteString)
        switch resource {
        case .hongKongHolidays:
            guard let result = try HongKongHolidayFeed.decode(data, now: now).first(where: { $0.year == year }) else {
                throw URLError(.cannotParseResponse)
            }
            return result
        case .holidays:
            struct Response: Decodable {
                struct Day: Decodable { let name: String; let date: String; let isOffDay: Bool }
                let year: Int
                let papers: [String]
                let days: [Day]
            }
            let response = try JSONDecoder().decode(Response.self, from: data)
            guard response.year == year, !response.papers.isEmpty,
                  response.papers.allSatisfy({ URL(string: $0)?.scheme == "https" }),
                  Set(response.days.map(\.date)).count == response.days.count else { throw URLError(.cannotParseResponse) }
            record.holidays = Dictionary(uniqueKeysWithValues: response.days.map {
                ($0.date, HolidayScheduleDay(kind: $0.isOffDay ? .rest : .work, name: $0.name))
            })
        case .solarTerms:
            guard let text = String(data: data, encoding: .utf8) else { throw URLError(.cannotParseResponse) }
            let names = "小寒 大寒 立春 雨水 驚蟄 春分 清明 穀雨 立夏 小滿 芒種 夏至 小暑 大暑 立秋 處暑 白露 秋分 寒露 霜降 立冬 小雪 大雪 冬至".split(separator: " ").map(String.init)
            let regex = try NSRegularExpression(pattern: "^(\\d{4})年(\\d+)月(\\d+)日\\s+\\S+\\s+星期\\S+\\s+(\\S+)\\s*$", options: .anchorsMatchLines)
            let input = text as NSString
            var dates: [String: String] = [:]
            for match in regex.matches(in: text, range: NSRange(location: 0, length: input.length)) {
                let values = (1...4).map { input.substring(with: match.range(at: $0)) }
                guard let parsedYear = Int(values[0]), parsedYear == year,
                      let month = Int(values[1]), let day = Int(values[2]), names.contains(values[3]), dates[values[3]] == nil else {
                    throw URLError(.cannotParseResponse)
                }
                dates[values[3]] = String(format: "%02d-%02d", month, day)
            }
            record.solarTerms = names.compactMap { dates[$0] }
        }
        guard record.isValid(for: resource, year: year) else { throw URLError(.cannotParseResponse) }
        return record
    }
}
