import SwiftUI

struct CalendarLaneStrip: View {
    let segments: [CalendarLaneSegment]
    let maximumLanes: Int
    let localization: Localization
    let onSelect: (CalendarTimelineTask) -> Void
    let onOverflow: () -> Void

    private var occupiedLanes: [Int] { Array(Set(segments.map(\.lane))).sorted() }
    private var visible: [CalendarLaneSegment] { segments.filter { occupiedLanes.prefix(maximumLanes).contains($0.lane) } }
    private var rowCount: Int { min(maximumLanes, occupiedLanes.count) }
    private var hiddenCount: Int { segments.count - visible.count }

    var body: some View {
        DebugComponentBoundary("CalendarLaneStrip") {
            VStack(alignment: .leading, spacing: 1) {
                if rowCount > 0 {
                    GeometryReader { geometry in
                        let column = geometry.size.width / 7
                        ForEach(visible) { segment in
                            Button { onSelect(segment.task) } label: {
                                HStack(spacing: 1) {
                                    if segment.continuesBefore { Image(systemName: "chevron.left") }
                                    Text(segment.task.title).lineLimit(1)
                                    Spacer(minLength: 0)
                                    if segment.continuesAfter { Image(systemName: "chevron.right") }
                                }
                                .font(.system(size: 9, weight: .medium))
                                .padding(.horizontal, 3)
                                .frame(width: max(0, CGFloat(segment.dayCount) * column - 2), height: 14)
                                .foregroundStyle(Color.timelineHex(segment.task.colorHex))
                                .background(Color.timelineHex(segment.task.colorHex).opacity(0.14), in: RoundedRectangle(cornerRadius: 3))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .offset(x: CGFloat(segment.startColumn) * column + 1, y: CGFloat(occupiedLanes.firstIndex(of: segment.lane) ?? 0) * 15)
                            .help(segment.task.title + "\n" + localization.date(segment.task.start) + " – " + localization.date(segment.task.end))
                        }
                    }
                    .frame(height: CGFloat(rowCount) * 15)
                }
                if hiddenCount > 0 {
                    Button(localization.format("另有 %@ 项，查看甘特图", String(hiddenCount)), action: onOverflow)
                        .font(.system(size: 9)).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
        }
    }
}

extension Color {
    static func timelineHex(_ hex: String) -> Color {
        let value = UInt64(hex, radix: 16) ?? 0x007AFF
        return Color(red: Double((value >> 16) & 255) / 255,
                     green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}
