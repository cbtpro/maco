import AppIntents
import Foundation
import WidgetKit

extension CalendarWidgetNavigationAction: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "日历操作" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [.previous: "上一页", .next: "下一页", .today: "今天", .month: "月视图", .week: "周视图"]
    }
}

struct CalendarWidgetControlIntent: AppIntent {
    static let title: LocalizedStringResource = "日历操作"
    static var openAppWhenRun: Bool { false }
    static var isDiscoverable: Bool { false }
    @Parameter(title: "日历操作") var action: CalendarWidgetNavigationAction

    init() { action = .today }
    init(_ action: CalendarWidgetNavigationAction) { self.action = action }

    func perform() async throws -> some IntentResult {
        let calendar = CalendarWidgetNavigation.calendar(for: CalendarWidgetStore().load())
        try CalendarWidgetNavigationStore().apply(action, calendar: calendar)
        DistributedNotificationCenter.default().postNotificationName(CalendarWidgetNavigationStore.changedNotification,
                                                                      object: nil, userInfo: nil, deliverImmediately: true)
        WidgetCenter.shared.reloadTimelines(ofKind: CalendarWidgetStore.kind)
        return .result()
    }
}
