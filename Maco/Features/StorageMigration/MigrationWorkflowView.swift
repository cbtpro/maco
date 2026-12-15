import SwiftUI
import AppKit

/// Presentation only: each dependency layer stays together when the graph wraps.
struct MigrationWorkflowLayout {
    struct Placement {
        let node: MigrationWorkflow.Node
        let frame: CGRect
        let layer: Int
        let band: Int
    }
    let placements: [Placement]
    let size: CGSize
    let columns: Int
    let cardHeight: CGFloat
    let bandTops: [CGFloat]

    init(layers: [[MigrationWorkflow.Node]], availableWidth: CGFloat) {
        let width = max(1, availableWidth.isFinite ? availableWidth : 640)
        let inset: CGFloat = min(20, width / 8), gap: CGFloat = 28
        let inner = max(1, width - inset * 2)
        columns = max(1, min(max(1, layers.count), Int((inner + gap) / (138 + gap))))
        let cardWidth = (inner - CGFloat(columns - 1) * gap) / CGFloat(columns)
        cardHeight = layers.joined().contains { $0.activity != nil } ? 120 : 72
        let rowGap: CGFloat = 12, bandGap: CGFloat = 40
        var values: [Placement] = [], tops: [CGFloat] = []
        var top: CGFloat = 24
        for first in stride(from: 0, to: layers.count, by: columns) {
            let band = first / columns
            let end = min(first + columns, layers.count)
            let rows = layers[first..<end].map(\.count).max() ?? 1
            let height = CGFloat(rows) * (cardHeight + rowGap) - rowGap
            tops.append(top)
            for layer in first..<end {
                let column = band.isMultiple(of: 2) ? layer - first : columns - 1 - (layer - first)
                let nodes = layers[layer]
                let y = top + CGFloat(rows - nodes.count) * (cardHeight + rowGap) / 2
                for (row, node) in nodes.enumerated() {
                    values.append(.init(node: node,
                        frame: CGRect(x: inset + CGFloat(column) * (cardWidth + gap),
                                      y: y + CGFloat(row) * (cardHeight + rowGap), width: cardWidth, height: cardHeight),
                        layer: layer, band: band))
                }
            }
            top += height + bandGap
        }
        placements = values; bandTops = tops
        size = CGSize(width: width, height: layers.isEmpty ? 0 : top - bandGap + 16)
    }

    /// Orthogonal routes follow the S turns, including reverse arrows on alternate rows.
    func route(from source: Placement, to target: Placement) -> [CGPoint] {
        let forward = source.band.isMultiple(of: 2)
        let targetForward = target.band.isMultiple(of: 2)
        let start = CGPoint(x: forward ? source.frame.maxX : source.frame.minX, y: source.frame.midY)
        let end = CGPoint(x: targetForward ? target.frame.minX : target.frame.maxX, y: target.frame.midY)
        if source.band == target.band, target.layer == source.layer + 1 {
            let middle = (start.x + end.x) / 2
            return [start, CGPoint(x: middle, y: start.y), CGPoint(x: middle, y: end.y), end]
        }
        // Adjacent rows turn around the outer edge, keeping parallel nodes unobstructed.
        if target.band == source.band + 1, target.layer == source.layer + 1 {
            let gutter: CGFloat = forward ? size.width - 7 : 7
            return [start, CGPoint(x: gutter, y: start.y), CGPoint(x: gutter, y: end.y), end]
        }
        // A dependency may skip layers. Use the inter-row corridor rather than crossing cards.
        let outputX = start.x + (forward ? 10 : -10)
        let inputX = end.x + (targetForward ? -10 : 10)
        let corridor = bandTops[target.band] - 12
        if source.band == target.band {
            return [start, CGPoint(x: outputX, y: start.y), CGPoint(x: outputX, y: corridor),
                    CGPoint(x: inputX, y: corridor), CGPoint(x: inputX, y: end.y), end]
        }
        let gutter: CGFloat = forward ? size.width - 7 : 7
        let sourceCorridor = bandTops[source.band] - 12
        return [start, CGPoint(x: outputX, y: start.y), CGPoint(x: outputX, y: sourceCorridor),
                CGPoint(x: gutter, y: sourceCorridor), CGPoint(x: gutter, y: corridor),
                CGPoint(x: inputX, y: corridor), CGPoint(x: inputX, y: end.y), end]
    }
}

enum MigrationProgressDisplayMode: String, CaseIterable, Identifiable {
    case overview, detailed
    var id: Self { self }
    var title: String { L10n.tr(self == .overview ? "概览" : "详细") }
}

struct MigrationWorkflowView: View {
    let workflow: MigrationWorkflow
    var paused = false
    var mode: MigrationProgressDisplayMode = .detailed
    var viewportHeight: CGFloat? = nil
    @State private var availableWidth: CGFloat = 640
    @State private var zoom: CGFloat = 1
    @State private var resetID = 0
    var visible: MigrationWorkflow { workflow.displaying(showCompleted: true, paused: paused) }
    private var layout: MigrationWorkflowLayout {
        .init(layers: (try? visible.layers()) ?? [], availableWidth: availableWidth)
    }
    var body: some View {
        DebugComponentBoundary("MigrationWorkflowView") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.format("阶段流程 · 未完成 %@ 个", String(workflow.remainingCount))).font(.caption.weight(.medium))
                    Spacer()
                    Button { zoom = max(0.5, zoom / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }
                        .help(L10n.tr("缩小流程图")).accessibilityLabel(L10n.tr("缩小流程图"))
                    Text(zoom, format: .percent.precision(.fractionLength(0))).font(.caption.monospacedDigit()).frame(width: 38)
                    Button { zoom = min(2.5, zoom * 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                        .help(L10n.tr("放大流程图")).accessibilityLabel(L10n.tr("放大流程图"))
                    Button(L10n.tr("复位")) { zoom = 1; resetID += 1 }
                }.buttonStyle(.borderless)
                Text(L10n.tr("拖拽画布移动 · 双指缩放 · 滚动查看全部阶段"))
                    .font(.caption2).foregroundStyle(.secondary)
                if visible.nodes.isEmpty {
                    Text(L10n.tr("所有阶段已完成")).font(.caption).foregroundStyle(.secondary)
                } else {
                    GeometryReader { geometry in
                        MigrationWorkflowCanvas(content: AnyView(diagramContent), size: layout.size,
                            zoom: $zoom, resetID: resetID, focusID: visible.focusID,
                            focusRect: layout.placements.first { $0.node.id == visible.focusID }?.frame)
                            .onAppear { availableWidth = geometry.size.width }
                            .onChange(of: geometry.size.width) { availableWidth = $0 }
                    }
                    .frame(height: viewportHeight ?? min(mode == .detailed ? 290 : 190, layout.size.height))
                    .background(MacoPalette.canvas, in: RoundedRectangle(cornerRadius: 12))
                }
                if mode == .detailed {
                    Text(L10n.tr("箭头表示依赖，同列表示无相互依赖；实际并发以节点执行状态为准。"))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }
    private var diagramContent: some View {
        let columns = (try? visible.layers()) ?? []
        let metrics = layout
        let inset = min(20, metrics.size.width / 8)
        let width = metrics.placements.first?.frame.width ?? 138
        return VStack(spacing: 40) {
            ForEach(Array(metrics.bandTops.indices), id: \.self) { band in
                HStack(alignment: .center, spacing: 28) {
                    ForEach(0..<metrics.columns, id: \.self) { slot in
                        let index = band * metrics.columns + (band.isMultiple(of: 2) ? slot : metrics.columns - 1 - slot)
                        if columns.indices.contains(index) {
                            VStack(spacing: 12) {
                                ForEach(columns[index]) { node in
                                    card(node).frame(width: width, height: metrics.cardHeight).id(node.id)
                                }
                            }.frame(width: width)
                        } else { Color.clear.frame(width: width, height: metrics.cardHeight) }
                    }
                }
            }
        }
        .padding(.horizontal, inset).padding(.top, 24).padding(.bottom, 16)
        .frame(width: metrics.size.width, height: metrics.size.height, alignment: .topLeading)
        .background(WorkflowConnections(layout: metrics))
    }

    private func card(_ node: MigrationWorkflow.Node) -> some View {
        let status = node.status
        let color: Color = status == .completed ? MacoPalette.success : status == .failed ? MacoPalette.danger : [.running, .waiting, .paused, .confirmation].contains(status) ? .accentColor : .secondary
        let symbol = status == .completed ? "checkmark.circle.fill" : status == .failed ? "xmark.circle.fill" : status == .paused ? "pause.circle.fill" : status == .confirmation ? "person.crop.circle.badge.checkmark" : status == .waiting ? "hourglass" : status == .running ? "arrow.triangle.2.circlepath" : status == .skipped ? "forward.end" : "circle"
        let title = L10n.tr(node.title)
        let dependencies = node.dependencies.compactMap { id in workflow.nodes.first { $0.id == id }.map { L10n.tr($0.title) } }.joined(separator: "、")
        let activitySummary: String
        if let activity = node.activity, status != .running, activity.finished != true, let name = activity.name {
            activitySummary = L10n.format("最近处理：%@", name)
        } else { activitySummary = node.activity?.summary ?? "" }
        let activityDescription = node.activity.map { activitySummary + " · " + $0.detail } ?? ""
        let dependencyDescription = dependencies.isEmpty ? "" : L10n.format("依赖：%@", dependencies)
        let description = [title, status.title, activityDescription, dependencyDescription].filter { !$0.isEmpty }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.medium)).lineLimit(2)
            HStack(spacing: 4) {
                if status == .running { MigrationRunningIcon().foregroundStyle(color) }
                else { Image(systemName: symbol).foregroundStyle(color) }
                Text(status.title).foregroundStyle(color)
                Spacer(minLength: 0)
                if let fraction = node.fraction, fraction.isFinite, !status.isFinished {
                    Text("\(Int(max(0, min(1, fraction)) * 100))%").monospacedDigit()
                }
            }.font(.caption2)
            if let activity = node.activity {
                Text(activitySummary).font(.caption2).lineLimit(2).truncationMode(.middle)
                if !activity.detail.isEmpty {
                    Text(activity.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2).monospacedDigit()
                }
            }
        }
        .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(color.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(color.opacity(0.45), lineWidth: status == .running ? 1.5 : 1))
        .debugComponent("MigrationWorkflowView.node", detail: title)
        .help(description + (node.activity?.operation == .readingArchive ? "\n" + L10n.tr("分包可能重复读取；包号不代表总进度。") : ""))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(description)
    }
}

/// Keep the repeating animation local to the active icon, independent of progress updates.
/// Removing this view when the node stops running also removes its animation.
private struct MigrationRunningIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotating = false

    var body: some View {
        DebugComponentBoundary("MigrationRunningIcon") {
            Image(systemName: "arrow.triangle.2.circlepath")
                .rotationEffect(.degrees(rotating ? 360 : 0))
                .animation(reduceMotion ? nil : .linear(duration: 1.2).repeatForever(autoreverses: false), value: rotating)
                .onAppear { rotating = !reduceMotion }
                .onChange(of: reduceMotion) { rotating = !$0 }
        }
    }
}


private struct WorkflowConnections: View {
    let layout: MigrationWorkflowLayout
    var body: some View {
        DebugComponentBoundary("WorkflowConnections") {
            Canvas { context, _ in
                let positions = Dictionary(uniqueKeysWithValues: layout.placements.map { ($0.node.id, $0) })
                for target in layout.placements {
                    for dependency in target.node.dependencies {
                        guard let source = positions[dependency] else { continue }
                        let points = layout.route(from: source, to: target)
                        var path = Path(); path.addLines(points)
                        context.stroke(path, with: .color(.secondary.opacity(0.6)), lineWidth: 1.5)
                        guard let end = points.last else { continue }
                        let direction: CGFloat = target.band.isMultiple(of: 2) ? 1 : -1
                        var arrow = Path(); arrow.move(to: end)
                        arrow.addLine(to: CGPoint(x: end.x - direction * 5, y: end.y - 3))
                        arrow.addLine(to: CGPoint(x: end.x - direction * 5, y: end.y + 3)); arrow.closeSubpath()
                        context.fill(arrow, with: .color(.secondary))
                    }
                }
            }.accessibilityHidden(true)
        }
    }
}

/// A native two-axis viewport keeps scrollers, trackpad magnification and mouse panning
/// working together. It preserves the user's viewport when progress values refresh.
struct MigrationWorkflowCanvas: NSViewRepresentable {
    let content: AnyView
    let size: CGSize
    @Binding var zoom: CGFloat
    let resetID: Int
    let focusID: String?
    let focusRect: CGRect?

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> WorkflowScrollView {
        let scroll = WorkflowScrollView()
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = false; scroll.drawsBackground = false
        scroll.allowsMagnification = true; scroll.minMagnification = 0.5; scroll.maxMagnification = 2.5
        let host = NSHostingView(rootView: content)
        host.frame = CGRect(origin: .zero, size: size)
        scroll.documentView = host
        context.coordinator.host = host
        context.coordinator.scroll = scroll
        let pan = NSPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        pan.buttonMask = 1
        scroll.addGestureRecognizer(pan)
        return scroll
    }
    func updateNSView(_ scroll: WorkflowScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.host?.rootView = content
        coordinator.host?.setFrameSize(size)
        scroll.zoomChanged = { value in
            DispatchQueue.main.async { if abs(zoom - value) > 0.001 { zoom = value } }
        }
        if abs(scroll.magnification - zoom) > 0.001 {
            let rect = scroll.documentVisibleRect
            scroll.setMagnification(zoom, centeredAt: CGPoint(x: rect.midX, y: rect.midY))
        }
        if coordinator.focusID != focusID || coordinator.resetID != resetID || coordinator.size != size {
            coordinator.focusID = focusID; coordinator.resetID = resetID; coordinator.size = size
            if let focusRect {
                DispatchQueue.main.async {
                    // Do not move the viewport on each byte-progress update.
                    coordinator.host?.scrollToVisible(focusRect.insetBy(dx: -12, dy: -12))
                }
            }
        }
    }
    final class Coordinator: NSObject {
        weak var scroll: NSScrollView?
        var host: NSHostingView<AnyView>?
        var focusID: String?
        var resetID = -1
        var size: CGSize = .zero
        @objc func pan(_ gesture: NSPanGestureRecognizer) {
            guard let scroll else { return }
            let clip = scroll.contentView
            let translation = gesture.translation(in: clip)
            var bounds = clip.bounds
            bounds.origin.x -= translation.x; bounds.origin.y -= translation.y
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
            gesture.setTranslation(.zero, in: clip)
        }
    }
}

final class WorkflowScrollView: NSScrollView {
    var zoomChanged: ((CGFloat) -> Void)?
    override func magnify(with event: NSEvent) {
        super.magnify(with: event)
        zoomChanged?(magnification)
    }
}
