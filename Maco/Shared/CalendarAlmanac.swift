import Foundation

enum CalendarHolidayRegion: String, Codable, CaseIterable, Identifiable {
    case mainlandChina, hongKong
    var id: Self { self }
    var title: String { L10n.tr(self == .mainlandChina ? "中国大陆" : "香港") }
    var resource: CalendarAlmanacCache.Resource { self == .mainlandChina ? .holidays : .hongKongHolidays }
}

struct CalendarDecorationSettings: Codable, Equatable {
    var highlightWeekends = true
    var showHolidays = true
    var showLunarDates = true
    var showSolarTerms = true
    var holidayRegion: CalendarHolidayRegion = .mainlandChina

    init() {}
    private enum CodingKeys: String, CodingKey {
        case highlightWeekends, showHolidays, showLunarDates, showSolarTerms, holidayRegion
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        highlightWeekends = try values.decodeIfPresent(Bool.self, forKey: .highlightWeekends) ?? true
        showHolidays = try values.decodeIfPresent(Bool.self, forKey: .showHolidays) ?? true
        showLunarDates = try values.decodeIfPresent(Bool.self, forKey: .showLunarDates) ?? true
        showSolarTerms = try values.decodeIfPresent(Bool.self, forKey: .showSolarTerms) ?? true
        holidayRegion = try values.decodeIfPresent(CalendarHolidayRegion.self, forKey: .holidayRegion) ?? .mainlandChina
    }
}

struct HolidayScheduleDay: Codable, Equatable {
    enum Kind: String, Codable { case rest, work }
    let kind: Kind
    let name: String
}

struct CalendarDayMetadata {
    let lunarMonth: Int
    let lunarDay: Int
    let isLeapMonth: Bool
    let festivals: [String]
    let solarTerm: String?
    let schedule: HolidayScheduleDay?
    let isWeekend: Bool

    func isDayOff(settings: CalendarDecorationSettings) -> Bool {
        if settings.showHolidays, let schedule { return schedule.kind == .rest }
        return settings.highlightWeekends && isWeekend
    }

    func subtitle(settings: CalendarDecorationSettings, localization: Localization) -> String {
        if settings.showHolidays, settings.holidayRegion == .hongKong, let schedule { return localization.tr(schedule.name) }
        if settings.showHolidays, let festival = festivals.first { return localization.tr(festival) }
        if settings.showSolarTerms, let solarTerm { return localization.tr(solarTerm) }
        return settings.showLunarDates ? lunarShort(localization: localization) : ""
    }

    func lunarShort(localization: Localization) -> String {
        guard (1...12).contains(lunarMonth), (1...30).contains(lunarDay) else { return "" }
        if !localization.languageIdentifier.hasPrefix("zh") { return "\(lunarMonth)/\(lunarDay)" }
        if lunarDay == 1 { return (isLeapMonth ? "闰" : "") + Self.monthNames[lunarMonth - 1] }
        return Self.dayNames[lunarDay - 1]
    }

    func details(settings: CalendarDecorationSettings, localization: Localization) -> String {
        var values: [String] = []
        if settings.showLunarDates, (1...12).contains(lunarMonth), (1...30).contains(lunarDay) {
            let date = localization.languageIdentifier.hasPrefix("zh")
                ? (isLeapMonth ? "闰" : "") + Self.monthNames[lunarMonth - 1] + Self.dayNames[lunarDay - 1]
                : "\(lunarMonth)/\(lunarDay)" + (isLeapMonth ? " (" + localization.tr("闰月") + ")" : "")
            values.append(localization.format("农历 %@", date))
        }
        if settings.showHolidays { values += festivals.map(localization.tr) }
        if settings.showSolarTerms, let solarTerm { values.append(localization.tr(solarTerm)) }
        if settings.showHolidays, let schedule {
            values.append(schedule.kind == .work ? localization.tr("补班")
                          : localization.format("%@假期", localization.tr(schedule.name)))
        }
        return values.joined(separator: " · ")
    }

    private static let monthNames = ["正月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "冬月", "腊月"]
    private static let dayNames = ["初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
                                   "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
                                   "廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十"]
}

/// Chinese holidays and solar terms refer to civil dates in China (UTC+8).
/// A cell's local year/month/day is mapped to noon in China, avoiding timezone shifts of its label.
enum CalendarAlmanac {
    private struct HolidayYear: Decodable {
        let source: String
        let days: [String: HolidayScheduleDay]
    }

    private static let holidays: [String: HolidayYear] = load("china-holidays") ?? [:]
    private static let hongKongHolidays: [String: HolidayYear] = load("hong-kong-holidays") ?? [:]
    private static let solarDates: [String: [String]] = load("solar-terms") ?? [:]
    static var holidayYears: [Int] { holidayYears(for: .mainlandChina) }
    static func holidayYears(for region: CalendarHolidayRegion) -> [Int] {
        let bundled = region == .mainlandChina ? holidays : hongKongHolidays
        return Array(Set(bundled.keys.compactMap(Int.init) + CalendarAlmanacCache.shared.years(for: region.resource))).sorted()
    }
    static var solarYears: [Int] { Array(Set(solarDates.keys.compactMap(Int.init) + CalendarAlmanacCache.shared.years(for: .solarTerms))).sorted() }

    private static let solarNames = ["小寒", "大寒", "立春", "雨水", "惊蛰", "春分", "清明", "谷雨", "立夏", "小满", "芒种", "夏至",
                                     "小暑", "大暑", "立秋", "处暑", "白露", "秋分", "寒露", "霜降", "立冬", "小雪", "大雪", "冬至"]
    private static let chinaGregorian: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()
    private static let chinese: Calendar = {
        var calendar = Calendar(identifier: .chinese)
        calendar.timeZone = chinaGregorian.timeZone
        return calendar
    }()

    static func metadata(for date: Date, calendar: Calendar, region: CalendarHolidayRegion = .mainlandChina, cache: CalendarAlmanacCache = .shared) -> CalendarDayMetadata {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 0, month = components.month ?? 0, day = components.day ?? 0
        let key = String(format: "%04d-%02d-%02d", year, month, day)
        let monthDay = String(format: "%02d-%02d", month, day)
        let chinaDate = chinaGregorian.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) ?? date
        let lunar = chinese.dateComponents([.month, .day], from: chinaDate)
        let lunarMonth = lunar.month ?? 0, lunarDay = lunar.day ?? 0
        let leap = lunar.isLeapMonth ?? false
        let term = (cache.load(.solarTerms, year: year)?.solarTerms ?? solarDates[String(year)]).flatMap { dates -> String? in
            guard dates.count == solarNames.count, let index = dates.firstIndex(of: monthDay) else { return nil }
            return solarNames[index]
        }
        var festivals: [String] = []
        if let name = fixedFestivals[monthDay] { festivals.append(name) }
        if !leap, let name = lunarFestivals[lunarMonth * 100 + lunarDay] { festivals.append(name) }
        if !leap, lunarMonth == 12,
           let tomorrow = chinaGregorian.date(byAdding: .day, value: 1, to: chinaDate),
           chinese.component(.month, from: tomorrow) == 1, chinese.component(.day, from: tomorrow) == 1 {
            festivals.append("除夕")
        }
        if term == "清明" { festivals.append("清明节") }
        return CalendarDayMetadata(lunarMonth: lunarMonth, lunarDay: lunarDay, isLeapMonth: leap,
                                   festivals: festivals, solarTerm: term, schedule: (cache.load(region.resource, year: year)?.holidays ?? (region == .mainlandChina ? holidays : hongKongHolidays)[String(year)]?.days)?[key],
                                   isWeekend: calendar.isDateInWeekend(date))
    }

    private static let fixedFestivals = ["01-01": "元旦", "02-14": "情人节", "03-08": "妇女节", "03-12": "植树节",
                                         "05-01": "劳动节", "05-04": "青年节", "06-01": "儿童节", "09-10": "教师节",
                                         "10-01": "国庆节", "12-04": "宪法日", "12-24": "平安夜", "12-25": "圣诞节"]
    private static let lunarFestivals = [101: "春节", 115: "元宵节", 202: "龙抬头", 505: "端午节", 707: "七夕",
                                         715: "中元节", 815: "中秋节", 909: "重阳节", 1208: "腊八节"]

    private static func load<T: Decodable>(_ name: String) -> T? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
