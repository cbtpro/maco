import SwiftUI

/// Shared calendar semantics and styling for the app and all widget sizes.
struct CalendarDateCell: View {
    enum Size {
        case app, widgetCompact, widgetLarge, widgetDense
        var height: CGFloat { self == .app ? 43 : (self == .widgetLarge ? 23 : (self == .widgetDense ? 15 : 17)) }
        var numberFont: CGFloat { self == .app ? 13 : (self == .widgetLarge ? 12 : (self == .widgetDense ? 8 : 9)) }
        var subtitleFont: CGFloat { self == .app ? 9 : (self == .widgetLarge ? 8 : (self == .widgetDense ? 5 : 6)) }
        var dotSize: CGFloat { self == .app ? 3 : (self == .widgetLarge ? 2 : 1) }
    }

    let date: Date
    let calendar: Calendar
    let metadata: CalendarDayMetadata
    let settings: CalendarDecorationSettings
    let localization: Localization
    let size: Size
    let isToday: Bool
    let isSelected: Bool
    let isInMonth: Bool
    var dotColors: [Color] = []
    var spacious = false

    private var isWorkday: Bool { settings.showHolidays && metadata.schedule?.kind == .work }
    private var isHoliday: Bool { settings.showHolidays && metadata.schedule?.kind == .rest }
    private var textColor: Color {
        if isToday { return .accentColor }
        if metadata.isDayOff(settings: settings) { return .red }
        return .primary
    }

    var body: some View {
        DebugComponentBoundary("CalendarDateCell") {
            VStack(spacing: 0) {
                Text("\(calendar.component(.day, from: date))")
                    .font(.system(size: spacious ? 24 : size.numberFont, weight: isToday ? .bold : .medium, design: .rounded))
                    .foregroundStyle(textColor)
                    .frame(height: spacious ? 28 : (size == .app ? 17 : (size == .widgetLarge ? 13 : (size == .widgetDense ? 9 : 10))))
                let subtitle = metadata.subtitle(settings: settings, localization: localization)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: (spacious ? 12 : size.subtitleFont)))
                        .foregroundStyle(isToday ? Color.accentColor : (isHoliday ? Color.red : .secondary))
                        .lineLimit(1).minimumScaleFactor(0.65)
                        .frame(height: spacious ? 18 : (size == .app ? 12 : (size == .widgetLarge ? 8 : (size == .widgetDense ? 5 : 6))))
                }
                HStack(spacing: 2) {
                    ForEach(Array(dotColors.prefix(3).enumerated()), id: \.offset) { _, color in
                        Circle().fill(color).frame(width: size.dotSize, height: size.dotSize)
                    }
                }
                .frame(height: size.dotSize)
            }
            .frame(maxWidth: .infinity)
            .frame(height: spacious ? 78 : size.height)
            .background {
                RoundedRectangle(cornerRadius: spacious ? 12 : (size == .app ? 7 : 4))
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : (isHoliday ? Color.red.opacity(0.06) : .clear))
            }
            .overlay {
                if isToday {
                    RoundedRectangle(cornerRadius: spacious ? 12 : (size == .app ? 7 : 4))
                        .strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isWorkday || isHoliday {
                    Text(localization.tr(isWorkday ? "班" : "休"))
                        .font(.system(size: size == .app ? 7 : 5, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, size == .app ? 2 : 1)
                        .background(isWorkday ? Color.orange : .red, in: RoundedRectangle(cornerRadius: 2))
                }
            }
            .opacity(isInMonth || isHoliday ? 1 : 0.4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityDescription)
        }
    }

    var accessibilityDescription: String {
        var parts = [localization.date(date, dateStyle: .complete, timeStyle: .omitted)]
        if isToday { parts.append(localization.tr("今天")) }
        let details = metadata.details(settings: settings, localization: localization)
        if !details.isEmpty { parts.append(details) }
        return parts.joined(separator: " · ")
    }
}
