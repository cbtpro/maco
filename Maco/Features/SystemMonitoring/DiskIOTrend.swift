import Foundation

struct DiskIOTrend: Equatable {
    struct Point: Identifiable, Equatable {
        let id: Int
        let uptime: TimeInterval
        let rate: DiskIORate
        let segment: Int
    }

    static let duration: TimeInterval = 300
    static let maximumPoints = 180
    private(set) var points: [Point] = []
    private(set) var latestUptime: TimeInterval = 0
    private var identity: String?
    private var segment = 0
    private var nextID = 0
    private var lastWasValid = false

    mutating func record(_ rate: DiskIORate?, at uptime: TimeInterval, identity: String? = nil) {
        guard uptime.isFinite else { return }
        if uptime < latestUptime || (identity != nil && self.identity != nil && self.identity != identity) {
            points = []; segment = 0; lastWasValid = false
        }
        if let identity { self.identity = identity }
        latestUptime = uptime
        if let rate, rate.readBytesPerSecond.isFinite, rate.writeBytesPerSecond.isFinite,
           rate.readBytesPerSecond >= 0, rate.writeBytesPerSecond >= 0 {
            if points.last?.uptime != uptime {
                points.append(.init(id: nextID, uptime: uptime, rate: rate, segment: segment))
                nextID += 1
            }
            lastWasValid = true
        } else {
            if lastWasValid { segment += 1 }
            lastWasValid = false
        }
        points.removeAll { $0.uptime < uptime - Self.duration }
        if points.count > Self.maximumPoints { points.removeFirst(points.count - Self.maximumPoints) }
    }

    func nearest(to uptime: TimeInterval) -> Point? {
        points.min { abs($0.uptime - uptime) < abs($1.uptime - uptime) }
    }
}
