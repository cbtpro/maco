import AppKit
import Combine
import Darwin
import Foundation

@MainActor
final class CountdownTimer: ObservableObject {
    static let shared: CountdownTimer = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
            return CountdownTimer(defaults: PreviewFixtures.defaults(), effectsEnabled: false)
        }
        #endif
        return CountdownTimer()
    }()

    @Published var durationMinutes: Int {
        didSet { defaults.set(durationMinutes, forKey: Keys.duration) }
    }
    @Published private(set) var isRunning = false
    @Published private(set) var secondsRemaining = 0

    private let defaults: UserDefaults
    private let monotonicNow: () -> TimeInterval
    private let wallNow: () -> Date
    private let effectsEnabled: Bool
    private let schedulesTimer: Bool
    private var deadline: TimeInterval?
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var subscriptions = Set<AnyCancellable>()

    private enum Keys {
        static let duration = "calendar_countdown_minutes"
        static let endDate = "calendar_countdown_end"
    }

    init(defaults: UserDefaults = .standard, effectsEnabled: Bool = true,
         schedulesTimer: Bool = true,
         monotonicNow: @escaping () -> TimeInterval = CountdownTimer.continuousTime,
         wallNow: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.effectsEnabled = effectsEnabled
        self.schedulesTimer = schedulesTimer
        self.monotonicNow = monotonicNow
        self.wallNow = wallNow
        let savedMinutes = defaults.integer(forKey: Keys.duration)
        self.durationMinutes = (1...60).contains(savedMinutes) ? savedMinutes : 10

        if let end = defaults.object(forKey: Keys.endDate) as? Date {
            let remaining = end.timeIntervalSince(wallNow())
            if remaining > 0 {
                run(for: min(remaining, 3600))
            } else {
                defaults.removeObject(forKey: Keys.endDate)
            }
        }
        if schedulesTimer {
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.tick() }
                .store(in: &subscriptions)
            NotificationCenter.default.publisher(for: .NSSystemClockDidChange)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.saveDeadline() }
                .store(in: &subscriptions)
        }
    }

    func start() {
        durationMinutes = min(max(durationMinutes, 1), 60)
        run(for: TimeInterval(durationMinutes * 60))
    }

    func cancel() { clear() }

    func tick() {
        guard let deadline else { return }
        let remaining = deadline - monotonicNow()
        guard remaining > 0 else {
            clear()
            if effectsEnabled && -remaining <= 10 { NSSound.beep() }
            return
        }
        secondsRemaining = Int(ceil(remaining))
    }

    var remainingText: String {
        String(format: "%d:%02d", secondsRemaining / 60, secondsRemaining % 60)
    }

    private func run(for duration: TimeInterval) {
        deadline = monotonicNow() + duration
        isRunning = true
        secondsRemaining = Int(ceil(duration))
        saveDeadline()
        timer?.invalidate()
        if effectsEnabled && activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: L10n.tr("倒计时"))
        }
        if schedulesTimer {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    private func saveDeadline() {
        guard let deadline else { return }
        defaults.set(wallNow().addingTimeInterval(deadline - monotonicNow()), forKey: Keys.endDate)
    }

    private func clear() {
        deadline = nil
        isRunning = false
        secondsRemaining = 0
        timer?.invalidate()
        timer = nil
        defaults.removeObject(forKey: Keys.endDate)
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    private nonisolated static func continuousTime() -> TimeInterval {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(mach_continuous_time()) * Double(info.numer) / Double(info.denom) / 1_000_000_000
    }
}
