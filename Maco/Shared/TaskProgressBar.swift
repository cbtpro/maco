import SwiftUI

/// Presentation only. Never advances a task, invents an ETA, or persists progress.
enum TaskProgressStatus: Hashable {
    case active, paused, waiting, confirmation, completed, failed, idle

    var title: String {
        switch self {
        case .active: return L10n.tr("正在处理")
        case .paused: return L10n.tr("已暂停")
        case .waiting: return L10n.tr("等待资源")
        case .confirmation: return L10n.tr("等待确认")
        case .completed: return L10n.tr("已完成")
        case .failed: return L10n.tr("未完成，请查看原因")
        case .idle: return L10n.tr("尚未开始")
        }
    }
}

struct TaskProgressPresentation: Equatable {
    let fraction: Double?
    let status: TaskProgressStatus
    init(fraction: Double?, status: TaskProgressStatus) {
        self.fraction = status == .completed ? 1 : fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
        self.status = status
    }
    var percentage: String? { fraction.map { "\(Int(($0 * 100).rounded(.down)))%" } }
    var valueDescription: String {
        let value = percentage ?? L10n.tr("进度暂无法估计")
        return status == .active ? value : status.title + " · " + value
    }
    func animates(reduceMotion: Bool, sceneActive: Bool) -> Bool {
        !reduceMotion && sceneActive && status == .active && (fraction ?? 0) < 1
    }
    static func smooths(from old: Double?, to next: Double?, sameOperation: Bool) -> Bool {
        guard sameOperation, let old, let next else { return false }
        return next > old
    }
}

/// Shared linear progress for batch, stage and overall work. Optional progress keeps
/// the same footprint while switching between indeterminate and determinate work.
struct TaskProgressBar: View {
    let title: String
    var fraction: Double?
    var status: TaskProgressStatus = .active
    /// Change when an operation/stage changes, even if its percentage happens to match.
    var operationID: String = ""
    var showsValue = true
    var detail: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var presentation: TaskProgressPresentation { .init(fraction: fraction, status: status) }
    var body: some View {
        DebugComponentBoundary("TaskProgressBar", detail: title) {
            VStack(alignment: .leading, spacing: 5) {
                if !title.isEmpty || showsValue {
                    HStack {
                        if !title.isEmpty { Text(title) }
                        Spacer(minLength: 8)
                        if showsValue { Text(presentation.valueDescription).monospacedDigit().foregroundStyle(.secondary) }
                    }.font(.caption).accessibilityHidden(true)
                }
                ProgressView(value: presentation.fraction)
                    .progressViewStyle(TaskProgressStyle(presentation: presentation, operationID: operationID,
                        motion: presentation.animates(reduceMotion: reduceMotion, sceneActive: scenePhase == .active)))
                    .accessibilityHidden(false)
                    .accessibilityLabel(title.isEmpty ? L10n.tr("任务进度") : title)
                    .accessibilityValue(presentation.valueDescription)
                if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary) }
            }
        }
    }
}

private struct TaskProgressStyle: ProgressViewStyle {
    let presentation: TaskProgressPresentation
    let operationID: String
    let motion: Bool
    func makeBody(configuration: Configuration) -> some View {
        TaskProgressTrack(presentation: .init(fraction: configuration.fractionCompleted, status: presentation.status),
            motion: motion).id(operationID).id(presentation.status).id(motion)
    }
}

private struct TaskProgressTrack: View {
    let presentation: TaskProgressPresentation
    let motion: Bool
    @State private var previousFraction: Double?
    init(presentation: TaskProgressPresentation, motion: Bool) {
        self.presentation = presentation; self.motion = motion
        _previousFraction = State(initialValue: presentation.fraction)
    }
    private var smoothing: Animation? {
        motion && TaskProgressPresentation.smooths(from: previousFraction, to: presentation.fraction, sameOperation: true)
            ? .easeOut(duration: 0.35) : nil
    }
    private var tint: Color {
        switch presentation.status {
        case .completed: return .green
        case .failed: return .orange
        case .paused, .waiting, .confirmation, .idle: return .secondary
        case .active: return .accentColor
        }
    }
    var body: some View {
        DebugComponentBoundary("TaskProgressTrack") {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.10))
                    if let fraction = presentation.fraction {
                        Capsule().fill(tint).frame(width: geometry.size.width * fraction)
                        if motion, fraction > 0 {
                            sweep(width: geometry.size.width)
                                .mask(alignment: .leading) { Capsule().frame(width: geometry.size.width * fraction) }
                        }
                    } else {
                        // Unknown progress never fills or travels across the track. The leading
                        // marker only breathes; its position and width cannot imply a percentage.
                        if motion {
                            TimelineView(.animation(minimumInterval: 1.0 / 24)) { context in
                                let phase = context.date.timeIntervalSinceReferenceDate * .pi
                                Capsule().fill(tint.opacity(0.6 + 0.2 * sin(phase)))
                                    .frame(width: min(6, geometry.size.width))
                            }
                        } else {
                            Capsule().fill(tint.opacity(0.65)).frame(width: min(6, geometry.size.width))
                        }
                    }
                }.clipShape(Capsule()).animation(smoothing, value: presentation.fraction)
            }
            .frame(height: 7)
            .onChange(of: presentation.fraction) { previousFraction = $0 }
        }
    }
    private func sweep(width: CGFloat) -> some View {
        // Only this narrow decorative layer ticks; progress values and parent screens do not.
        TimelineView(.animation(minimumInterval: 1.0 / 24)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4) / 2.4
            let span = max(24, width * 0.30)
            Rectangle()
                .fill(LinearGradient(colors: [.clear, .white.opacity(0.30), .clear],
                    startPoint: .leading, endPoint: .trailing))
                .frame(width: span)
                .offset(x: CGFloat(phase) * (width + span) - span)
        }.allowsHitTesting(false)
    }
}
