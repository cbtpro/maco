#if DEBUG
import Foundation

/// Keeps interactive previews separate from the application's persisted settings.
private final class PreviewDefaults: UserDefaults {
    private var values: [String: Any] = [:]

    init() {
        super.init(suiteName: "com.example.maco.preview")!
    }

    override func object(forKey key: String) -> Any? { values[key] }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    override func integer(forKey key: String) -> Int { values[key] as? Int ?? 0 }
    override func double(forKey key: String) -> Double { values[key] as? Double ?? 0 }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func set(_ value: Int, forKey key: String) { values[key] = value }
    override func set(_ value: Double, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values.removeValue(forKey: key) }
}

private struct PreviewOverviewProvider: SystemOverviewProviding {
    func fetch() -> SystemOverview {
        SystemOverview(operatingSystem: "macOS 15.0", physicalMemory: 16_000_000_000,
            volumes: [
                StorageVolume(id: "internal", url: URL(fileURLWithPath: "/"), name: "Macintosh HD",
                    isInternal: true, isReadOnly: false, format: "APFS",
                    space: .init(capacity: 1_000_000_000_000, available: 480_000_000_000)),
                StorageVolume(id: "external", url: URL(fileURLWithPath: "/Volumes/External SSD"), name: "External SSD",
                    isInternal: false, isReadOnly: false, format: "APFS",
                    space: .init(capacity: 2_000_000_000_000, available: 1_300_000_000_000))
            ])
    }
}

@MainActor
private final class PreviewCalendarService: CalendarServing {
    var access: CalendarAccess
    private let sources = [
        CalendarSource(id: "work", title: "工作", source: "示例", colorHex: "007AFF", canWrite: true),
        CalendarSource(id: "personal", title: "个人", source: "示例", colorHex: "34C759", canWrite: true)
    ]
    private var entries: [CalendarEntry]

    init(access: CalendarAccess) {
        self.access = access
        let now = Date()
        let start = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: now) ?? now
        entries = [
            CalendarEntry(id: "meeting", title: "项目例会", start: start, end: start.addingTimeInterval(3600),
                          isAllDay: false, calendarID: "work", calendarTitle: "工作", colorHex: "007AFF",
                          location: "会议室", notes: "预览示例日程", url: nil, isRecurring: false, canDelete: true),
            CalendarEntry(id: "personal", title: "阅读时间", start: start.addingTimeInterval(7200),
                          end: start.addingTimeInterval(10800), isAllDay: false, calendarID: "personal",
                          calendarTitle: "个人", colorHex: "34C759", location: nil, notes: nil, url: nil,
                          isRecurring: false, canDelete: true)
        ]
    }

    func requestAccess() async throws -> Bool { access = .authorized; return true }
    func calendars() -> [CalendarSource] { sources }
    func events(from: Date, to: Date, calendarIDs: Set<String>) -> [CalendarEntry] {
        entries.filter { calendarIDs.contains($0.calendarID) && $0.start < to && $0.end > from }
    }
    func create(_ event: NewCalendarEvent) throws {
        guard let calendar = sources.first(where: { $0.id == event.calendarID }) else { throw CalendarError.unavailable }
        entries.append(CalendarEntry(id: UUID().uuidString, title: event.title, start: event.start, end: event.end,
                                     isAllDay: event.isAllDay, calendarID: calendar.id, calendarTitle: calendar.title,
                                     colorHex: calendar.colorHex, location: event.location, notes: event.notes,
                                     url: nil, isRecurring: event.recurrence != .none, canDelete: true))
    }
    func delete(_ event: CalendarEntry, span: CalendarDeleteSpan) throws {
        entries.removeAll { $0.id == event.id }
    }
}

@MainActor
private final class PreviewReminderService: RemindersServing {
    var access: CalendarAccess = .authorized
    private var entries: [ReminderEntry] = [
        ReminderEntry(id: "preview-reminder", reminderID: "preview-reminder", title: "准备会议材料",
                      dueDate: Date(), hasTime: false, listID: "preview-list", listTitle: "示例",
                      isCompleted: false, isRecurring: false, isFutureOccurrence: false, canWrite: true)
    ]

    func requestAccess() async throws -> Bool { access = .authorized; return true }
    func lists() -> [CalendarSource] {
        [CalendarSource(id: "preview-list", title: "示例", source: "示例", colorHex: "007AFF", canWrite: true)]
    }
    func reminders(listIDs: Set<String>, from: Date, to: Date, showCompleted: Bool) async -> [ReminderEntry] {
        entries.filter { listIDs.contains($0.listID) && (showCompleted || !$0.isCompleted) }
    }
    func setCompleted(_ entry: ReminderEntry, completed: Bool) throws {
        entries = entries.map {
            guard $0.id == entry.id else { return $0 }
            return ReminderEntry(id: $0.id, reminderID: $0.reminderID, title: $0.title, dueDate: $0.dueDate,
                                 hasTime: $0.hasTime, listID: $0.listID, listTitle: $0.listTitle,
                                 isCompleted: completed, isRecurring: $0.isRecurring,
                                 isFutureOccurrence: $0.isFutureOccurrence, canWrite: $0.canWrite)
        }
    }
}

@MainActor
enum PreviewFixtures {
    static func defaults() -> UserDefaults { PreviewDefaults() }
    static func overview() -> SystemOverviewProviding { PreviewOverviewProvider() }

    static func calendar(access: CalendarAccess = .authorized) -> CalendarViewModel {
        let model = CalendarViewModel(service: PreviewCalendarService(access: access),
                                      defaults: PreviewDefaults(), observeSystemChanges: false)
        model.refresh()
        return model
    }

    static func reminders() -> ReminderViewModel {
        let defaults = PreviewDefaults()
        defaults.set(true, forKey: "calendar_reminders_enabled")
        let model = ReminderViewModel(service: PreviewReminderService(), defaults: defaults, observeSystemChanges: false)
        model.refresh()
        return model
    }

    static func network() -> MonitorStore {
        let store = MonitorStore(defaults: PreviewDefaults(), startServices: false,
                                 notificationsEnabled: false, systemIntegrationEnabled: false,
                                 pingOverride: { _, _, _ in 24 },
                                 targetProbeOverride: { _ in (true, 24) })
        let now = Date()
        let target = MonitorTarget(name: "示例服务", address: "example.invalid", type: .http,
                                   isOnline: true, latencyMs: 24, lastChecked: now)
        store.targets = [target]
        store.networkStatus = .online
        store.currentLatencyMs = 24
        store.checkResults = (0..<8).map { index in
            CheckResult(targetId: target.id, targetName: target.name, isOnline: true,
                        latencyMs: Double(18 + index * 2),
                        timestamp: now.addingTimeInterval(Double(index - 7) * 60))
        }
        return store
    }

    static func event() -> CalendarEntry {
        let now = Date()
        return CalendarEntry(id: "preview", title: "项目例会", start: now, end: now.addingTimeInterval(3600),
                             isAllDay: false, calendarID: "work", calendarTitle: "工作", colorHex: "007AFF",
                             location: "会议室", notes: "预览示例日程", url: nil,
                             isRecurring: false, canDelete: true)
    }
}
#endif
