import Foundation

/// Bounds the caller's wait even when macOS privacy or a filesystem stalls inside open/stat.
/// Coalesces each pending path and limits blocked workers; it never bypasses OS authorization.
final class BoundedFileProbe<Value>: @unchecked Sendable {
    private final class Entry: @unchecked Sendable {
        let completion = DispatchGroup()
        var value: Value?
        init() { completion.enter() }
    }
    private let lock = NSLock()
    private var inFlight: [String: Entry] = [:]
    private let queue: OperationQueue = {
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 2; queue.qualityOfService = .utility; return queue
    }()
    func read(_ path: String, timeout: TimeInterval = 0.2, loader: @escaping () -> Value?) -> Value? {
        guard timeout.isFinite else { return nil }
        lock.lock()
        let entry: Entry
        if let pending = inFlight[path] { entry = pending }
        else {
            guard inFlight.count < 32 else { lock.unlock(); return nil }
            entry = Entry(); inFlight[path] = entry
            queue.addOperation { [self, entry] in
                entry.value = loader()
                lock.lock(); inFlight.removeValue(forKey: path); lock.unlock(); entry.completion.leave()
            }
        }
        lock.unlock()
        guard entry.completion.wait(timeout: .now() + max(0, min(1, timeout))) == .success else { return nil }
        return entry.value
    }
}
