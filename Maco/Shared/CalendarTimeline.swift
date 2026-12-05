import Foundation

struct CalendarTimelineTask: Codable, Equatable, Identifiable {
    enum Source: String, Codable { case event, reminder }
    let id: String
    let title: String
    let start: Date
    let end: Date
    let colorHex: String
    var source: Source = .event
    var isCompleted = false
    var isMilestone: Bool { source == .reminder || start == end }
}

struct CalendarTimelinePlacement: Identifiable {
    let task: CalendarTimelineTask
    let lane: Int
    let startColumn: Int
    let endColumn: Int // exclusive; midnight event ends never occupy the following day
    let continuesBefore: Bool
    let continuesAfter: Bool
    var id: String { task.id }
}

struct CalendarLaneSegment: Identifiable {
    let task: CalendarTimelineTask
    let lane: Int
    let startColumn: Int
    let dayCount: Int
    let continuesBefore: Bool
    let continuesAfter: Bool
    var id: String { task.id }
}

/// Allocates lanes across the whole visible range before splitting at week boundaries.
/// Civil-day arithmetic preserves alignment across DST and exclusive all-day event ends.
struct CalendarTimelineLayout {
    let placements: [CalendarTimelinePlacement]
    let dayCount: Int
    var laneCount: Int { (placements.map(\.lane).max() ?? -1) + 1 }

    init(tasks: [CalendarTimelineTask], start: Date, dayCount: Int, calendar: Calendar, multiDayOnly: Bool = false) {
        self.dayCount = max(0, dayCount)
        let origin = calendar.startOfDay(for: start)
        var seen = Set<String>()
        let intervals = tasks.compactMap { task -> (CalendarTimelineTask, Int, Int)? in
            guard task.end >= task.start, seen.insert(task.id).inserted else { return nil }
            let first = calendar.startOfDay(for: task.start)
            let endDay = calendar.startOfDay(for: task.end)
            let last: Date
            if task.end > task.start && task.end == endDay {
                guard let previous = calendar.date(byAdding: .day, value: -1, to: endDay) else { return nil }
                last = previous
            } else { last = endDay }
            guard !multiDayOnly || first < last,
                  let lower = calendar.dateComponents([.day], from: origin, to: first).day,
                  let inclusiveEnd = calendar.dateComponents([.day], from: origin, to: last).day,
                  lower < dayCount, inclusiveEnd >= 0, dayCount > 0 else { return nil }
            return (task, lower, inclusiveEnd + 1)
        }.sorted {
            if $0.1 != $1.1 { return $0.1 < $1.1 }
            if $0.2 != $1.2 { return $0.2 > $1.2 }
            return $0.0.id < $1.0.id
        }
        var laneEnds: [Int] = []
        var result: [CalendarTimelinePlacement] = []
        for (task, lower, upper) in intervals {
            let clippedStart = max(0, lower), clippedEnd = min(dayCount, upper)
            let lane = laneEnds.firstIndex { $0 <= clippedStart } ?? laneEnds.count
            if lane == laneEnds.count { laneEnds.append(clippedEnd) } else { laneEnds[lane] = clippedEnd }
            result.append(CalendarTimelinePlacement(task: task, lane: lane, startColumn: clippedStart,
                                                    endColumn: clippedEnd, continuesBefore: lower < 0,
                                                    continuesAfter: upper > dayCount))
        }
        placements = result
    }

    func segments(in columns: Range<Int>) -> [CalendarLaneSegment] {
        placements.compactMap { placement in
            let lower = max(columns.lowerBound, placement.startColumn)
            let upper = min(columns.upperBound, placement.endColumn)
            guard lower < upper else { return nil }
            return CalendarLaneSegment(task: placement.task, lane: placement.lane,
                                       startColumn: lower - columns.lowerBound, dayCount: upper - lower,
                                       continuesBefore: placement.continuesBefore || placement.startColumn < columns.lowerBound,
                                       continuesAfter: placement.continuesAfter || placement.endColumn > columns.upperBound)
        }
    }
}
