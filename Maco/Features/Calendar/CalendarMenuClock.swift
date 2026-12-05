import Combine
import Foundation

@MainActor
final class CalendarMenuClock: ObservableObject {
    @Published private(set) var date = Date()
    private var timer: AnyCancellable?

    init() {
        timer = Timer.publish(every: 60, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] now in
                guard let self, !Calendar.current.isDate(self.date, inSameDayAs: now) else { return }
                self.date = now
            }
    }
}
