import Combine
import Foundation
import WidgetKit

/// Publishes today's calendar independently of the month currently being browsed in Maco.
@MainActor
final class CalendarWidgetPublisher: ObservableObject {
    private let model: CalendarViewModel
    private let service: CalendarServing
    private let store: CalendarWidgetStore
    private let reload: () -> Void
    private var subscriptions = Set<AnyCancellable>()

    init(model: CalendarViewModel? = nil, service: CalendarServing? = nil,
         store: CalendarWidgetStore = CalendarWidgetStore(),
         reload: @escaping () -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: CalendarWidgetStore.kind) }) {
        let model = model ?? CalendarViewModel.shared
        self.model = model
        self.service = service ?? EventKitCalendarService()
        self.store = store
        self.reload = reload
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        #endif
        model.objectWillChange
            .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.publish() }
            .store(in: &subscriptions)
        Timer.publish(every: 900, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.model.refresh() }
            .store(in: &subscriptions)
        model.refresh()
        publish()
    }

    func publish(now: Date = Date()) {
        let calendar = model.calendar
        let grid = CalendarGrid(month: now, calendar: calendar)
        guard let start = grid.days.first,
              let end = calendar.date(byAdding: .day, value: 70, to: calendar.startOfDay(for: now)) else { return }
        let authorized = service.access == .authorized
        let entries = authorized
            ? service.events(from: start, to: end, calendarIDs: model.selectedCalendarIDs)
            : []
        let snapshot = CalendarWidgetSnapshot(
            updatedAt: now, range: DateInterval(start: start, end: end), authorized: authorized,
            firstWeekday: calendar.firstWeekday, showsEventDots: model.showEventDots,
            events: entries.map {
                CalendarWidgetEvent(id: $0.id, title: $0.title, start: $0.start, end: $0.end,
                                    isAllDay: $0.isAllDay, colorHex: $0.colorHex,
                                    showsDot: model.dotCalendarIDs.contains($0.calendarID),
                                    location: model.showLocations ? $0.location : nil)
            }, languageIdentifier: L10n.languageIdentifier
        )
        // Avoid consuming the widget refresh budget when only the selected date changed.
        if let previous = store.load(), previous.range == snapshot.range,
           previous.authorized == snapshot.authorized, previous.firstWeekday == snapshot.firstWeekday,
           previous.showsEventDots == snapshot.showsEventDots, previous.events == snapshot.events,
           previous.languageIdentifier == snapshot.languageIdentifier { return }
        do {
            try store.save(snapshot)
            reload()
        } catch {
            // The app remains usable when an unsigned development build cannot access its app group.
            NSLog("Calendar widget snapshot could not be saved: %@", error.localizedDescription)
        }
    }
}
