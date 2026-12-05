import AppKit
import EventKit
import Foundation

struct ReminderEntry: Identifiable, Equatable {
    let id: String
    let reminderID: String
    let title: String
    let dueDate: Date
    let hasTime: Bool
    let listID: String
    let listTitle: String
    let isCompleted: Bool
    let isRecurring: Bool
    let isFutureOccurrence: Bool
    let canWrite: Bool
}

@MainActor
protocol RemindersServing {
    var access: CalendarAccess { get }
    func requestAccess() async throws -> Bool
    func lists() -> [CalendarSource]
    func reminders(listIDs: Set<String>, from: Date, to: Date, showCompleted: Bool) async -> [ReminderEntry]
    func setCompleted(_ entry: ReminderEntry, completed: Bool) throws
}

@MainActor
final class EventKitReminderService: RemindersServing {
    private let store = EKEventStore()

    var access: CalendarAccess {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        if #available(macOS 14.0, *) {
            switch status {
            case .fullAccess: return .authorized
            case .notDetermined: return .notDetermined
            case .restricted: return .restricted
            default: return .denied
            }
        } else {
            switch status {
            case .authorized: return .authorized
            case .notDetermined: return .notDetermined
            case .restricted: return .restricted
            default: return .denied
            }
        }
    }

    func requestAccess() async throws -> Bool {
        let granted: Bool = try await withCheckedThrowingContinuation { continuation in
            let completion: @Sendable (Bool, Error?) -> Void = { granted, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: granted) }
            }
            if #available(macOS 14.0, *) {
                store.requestFullAccessToReminders(completion: completion)
            } else {
                store.requestAccess(to: .reminder, completion: completion)
            }
        }
        if granted { store.reset() }
        return granted
    }

    func lists() -> [CalendarSource] {
        guard access == .authorized else { return [] }
        return store.calendars(for: .reminder).map {
            let cgColor: CGColor? = $0.cgColor
            let color = cgColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB)
                ?? NSColor(srgbRed: 0, green: 0.478, blue: 1, alpha: 1)
            let hex = String(format: "%02X%02X%02X",
                             Int(color.redComponent * 255), Int(color.greenComponent * 255), Int(color.blueComponent * 255))
            return CalendarSource(id: $0.calendarIdentifier, title: $0.title, source: $0.source?.title ?? L10n.tr("其他"),
                                  colorHex: hex, canWrite: $0.allowsContentModifications)
        }.sorted { ($0.source, $0.title) < ($1.source, $1.title) }
    }

    func reminders(listIDs: Set<String>, from: Date, to: Date, showCompleted: Bool) async -> [ReminderEntry] {
        guard access == .authorized, !listIDs.isEmpty else { return [] }
        let lists = store.calendars(for: .reminder).filter { listIDs.contains($0.calendarIdentifier) }
        guard !lists.isEmpty else { return [] }
        let predicate = showCompleted
            ? store.predicateForReminders(in: lists)
            : store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: lists)
        return await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { [weak self] reminders in
                DispatchQueue.global(qos: .userInitiated).async {
                    let entries = Self.entries(reminders ?? [], from: from, to: to, showCompleted: showCompleted)
                    Task { @MainActor in
                        guard let self, self.access == .authorized else {
                            continuation.resume(returning: [])
                            return
                        }
                        continuation.resume(returning: entries)
                    }
                }
            }
        }
    }

    private nonisolated static func entries(_ reminders: [EKReminder], from: Date, to: Date, showCompleted: Bool) -> [ReminderEntry] {
        var result: [ReminderEntry] = []
        for reminder in reminders where showCompleted || !reminder.isCompleted {
            guard let (due, hasTime, calendar) = dueDetails(for: reminder) else { continue }
            func add(_ date: Date, future: Bool) {
                result.append(ReminderEntry(
                    id: "\(reminder.calendarItemIdentifier):\(date.timeIntervalSinceReferenceDate)",
                    reminderID: reminder.calendarItemIdentifier, title: reminder.title ?? L10n.tr("无标题"), dueDate: date,
                    hasTime: hasTime, listID: reminder.calendar.calendarIdentifier, listTitle: reminder.calendar.title,
                    isCompleted: reminder.isCompleted, isRecurring: reminder.hasRecurrenceRules,
                    isFutureOccurrence: future, canWrite: reminder.calendar.allowsContentModifications
                ))
            }
            // Current overdue reminders are retained even outside the visible month.
            if ReminderDateRange.includesCurrent(due: due, completed: reminder.isCompleted, end: to) {
                add(due, future: false)
            }
            if !reminder.isCompleted, let rule = reminder.recurrenceRules?.first,
               let dates = ReminderRecurrence.dates(for: rule, start: due, calendar: calendar, from: from, to: to) {
                dates.forEach { add($0, future: true) }
            }
        }
        return result.sorted { $0.dueDate < $1.dueDate }
    }

    func setCompleted(_ entry: ReminderEntry, completed: Bool) throws {
        guard access == .authorized, !entry.isFutureOccurrence,
              let reminder = store.calendarItem(withIdentifier: entry.reminderID) as? EKReminder else {
            throw CalendarError.unavailable
        }
        guard reminder.calendar.allowsContentModifications else { throw CalendarError.readOnly }
        // Refuse stale writes if another device changed the reminder after it was shown.
        guard reminder.calendar.calendarIdentifier == entry.listID,
              reminder.isCompleted == entry.isCompleted,
              let (due, _, _) = Self.dueDetails(for: reminder),
              abs(due.timeIntervalSince(entry.dueDate)) < 1 else {
            throw CalendarError.unavailable
        }
        reminder.isCompleted = completed
        do {
            try store.save(reminder, commit: true)
        } catch {
            reminder.isCompleted = entry.isCompleted
            throw error
        }
    }

    private nonisolated static func dueDetails(for reminder: EKReminder) -> (Date, Bool, Calendar)? {
        guard var components = reminder.dueDateComponents else { return nil }
        let hasTime = components.hour != nil
        var calendar = components.calendar ?? Calendar(identifier: .gregorian)
        calendar.timeZone = hasTime ? (components.timeZone ?? .current) : .current
        components.calendar = nil
        components.timeZone = nil
        guard let due = calendar.date(from: components) else { return nil }
        return (due, hasTime, calendar)
    }
}

enum ReminderDateRange {
    static func includesCurrent(due: Date, completed: Bool, end: Date,
                                now: Date = Date(), calendar: Calendar = .current) -> Bool {
        due < end || (!completed && due < calendar.startOfDay(for: now))
    }
}

enum ReminderRecurrence {
    static func dates(for rule: EKRecurrenceRule, start: Date, calendar: Calendar, from: Date, to: Date) -> [Date]? {
        RecurrenceDates(rule, start, calendar, from, to)
    }
}
