import AppKit
import EventKit
import Foundation

@MainActor
protocol CalendarServing {
    var access: CalendarAccess { get }
    func requestAccess() async throws -> Bool
    func calendars() -> [CalendarSource]
    func events(from: Date, to: Date, calendarIDs: Set<String>) -> [CalendarEntry]
    func create(_ event: NewCalendarEvent) throws
    func delete(_ event: CalendarEntry, span: CalendarDeleteSpan) throws
}

@MainActor
final class EventKitCalendarService: CalendarServing {
    private let store = EKEventStore()
    private var accessRequest: Task<Bool, Error>?
    private var eventCache: [String: EKEvent] = [:]

    var access: CalendarAccess {
        let status = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14.0, *) {
            switch status {
            case .fullAccess: return .authorized
            case .writeOnly: return .writeOnly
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
        if access == .authorized { return true }
        guard access == .notDetermined || access == .writeOnly else { return false }
        if let accessRequest { return try await accessRequest.value }
        let store = self.store
        let request = Task<Bool, Error> {
            let granted: Bool = try await withCheckedThrowingContinuation { continuation in
                let completion: @Sendable (Bool, Error?) -> Void = { granted, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: granted) }
                }
                if #available(macOS 14.0, *) {
                    store.requestFullAccessToEvents(completion: completion)
                } else {
                    store.requestAccess(to: .event, completion: completion)
                }
            }
            if granted { store.reset() }
            return granted
        }
        accessRequest = request
        defer { accessRequest = nil }
        return try await request.value
    }

    func calendars() -> [CalendarSource] {
        guard access == .authorized else { return [] }
        return store.calendars(for: .event).map {
            CalendarSource(id: $0.calendarIdentifier, title: $0.title, source: $0.source?.title ?? L10n.tr("其他"),
                           colorHex: colorHex($0.cgColor), canWrite: $0.allowsContentModifications)
        }.sorted { ($0.source, $0.title) < ($1.source, $1.title) }
    }

    func events(from start: Date, to end: Date, calendarIDs: Set<String>) -> [CalendarEntry] {
        guard access == .authorized, !calendarIDs.isEmpty else {
            eventCache.removeAll()
            return []
        }
        let calendars = store.calendars(for: .event).filter { calendarIDs.contains($0.calendarIdentifier) }
        guard !calendars.isEmpty else {
            eventCache.removeAll()
            return []
        }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
        eventCache.removeAll()
        return store.events(matching: predicate).map { event in
            let id = "\(event.eventIdentifier ?? event.calendarItemIdentifier):\(event.startDate.timeIntervalSinceReferenceDate)"
            eventCache[id] = event
            let attendees = event.attendees ?? []
            return CalendarEntry(
                id: id, title: event.title ?? L10n.tr("无标题"), start: event.startDate, end: event.endDate,
                isAllDay: event.isAllDay, calendarID: event.calendar.calendarIdentifier,
                calendarTitle: event.calendar.title, colorHex: colorHex(event.calendar.cgColor),
                location: event.location, notes: event.notes, url: event.url,
                isRecurring: event.hasRecurrenceRules, canDelete: event.calendar.allowsContentModifications,
                attendees: attendees.prefix(50).enumerated().map { index, attendee in
                    CalendarAttendee(id: "\(index)", name: attendee.name ?? L10n.tr("参与者"),
                                     status: attendeeStatus(attendee.participantStatus),
                                     isCurrentUser: attendee.isCurrentUser)
                },
                additionalAttendeeCount: max(0, attendees.count - 50)
            )
        }.sorted { ($0.start, $0.title) < ($1.start, $1.title) }
    }

    func create(_ draft: NewCalendarEvent) throws {
        guard access == .authorized else { throw CalendarError.unavailable }
        guard !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              draft.end > draft.start,
              draft.url.isEmpty || (URL(string: draft.url)?.scheme != nil) else {
            throw CalendarError.invalidEvent
        }
        guard let calendar = store.calendar(withIdentifier: draft.calendarID) else { throw CalendarError.unavailable }
        guard calendar.allowsContentModifications else { throw CalendarError.readOnly }
        let event = EKEvent(eventStore: store)
        event.calendar = calendar
        event.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        event.startDate = draft.start
        event.endDate = draft.end
        event.isAllDay = draft.isAllDay
        event.location = draft.location.isEmpty ? nil : draft.location
        event.notes = draft.notes.isEmpty ? nil : draft.notes
        event.url = draft.url.isEmpty ? nil : URL(string: draft.url)
        for alert in Set(draft.alertOffsets).sorted().prefix(3) {
            event.addAlarm(EKAlarm(relativeOffset: alert))
        }
        if draft.recurrence != .none {
            let frequency: EKRecurrenceFrequency
            let interval: Int
            switch draft.recurrence {
            case .daily: frequency = .daily; interval = 1
            case .weekly: frequency = .weekly; interval = 1
            case .biweekly: frequency = .weekly; interval = 2
            case .monthly: frequency = .monthly; interval = 1
            case .yearly: frequency = .yearly; interval = 1
            case .none: return
            }
            let end = draft.recurrenceEnd.map { EKRecurrenceEnd(end: $0) }
            event.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: frequency, interval: interval, end: end))
        }
        try store.save(event, span: .thisEvent, commit: true)
    }

    func delete(_ entry: CalendarEntry, span: CalendarDeleteSpan) throws {
        guard access == .authorized, let event = eventCache[entry.id] else { throw CalendarError.unavailable }
        guard event.calendar.allowsContentModifications else { throw CalendarError.readOnly }
        try store.remove(event, span: span == .future ? .futureEvents : .thisEvent, commit: true)
    }

    private func colorHex(_ cgColor: CGColor?) -> String {
        let color = cgColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB)
            ?? NSColor(srgbRed: 0, green: 0.478, blue: 1, alpha: 1)
        return String(format: "%02X%02X%02X",
                      Int(color.redComponent * 255), Int(color.greenComponent * 255), Int(color.blueComponent * 255))
    }

    private func attendeeStatus(_ status: EKParticipantStatus) -> String {
        switch status {
        case .accepted: return L10n.tr("已接受")
        case .declined: return L10n.tr("已拒绝")
        case .tentative: return L10n.tr("待定")
        case .delegated: return L10n.tr("已委派")
        case .pending: return L10n.tr("待回复")
        case .completed: return L10n.tr("已完成")
        case .inProcess: return L10n.tr("进行中")
        default: return L10n.tr("未知")
        }
    }
}
