import SwiftUI

private struct DashboardFullWidthKey: LayoutValueKey { static let defaultValue = false }

/// Row packing gives every card in a row the same height without fixing text height.
struct DashboardGrid: Layout {
    var columns: Int
    var spacing: CGFloat
    static func columnCount(width: CGFloat, preferred: Int) -> Int {
        min(max(1, preferred), max(1, Int((max(0, width) + 20) / 340)))
    }
    static func frames(width: CGFloat, columns: Int, spacing: CGFloat, full: [Bool], height: (Int, CGFloat) -> CGFloat) -> [CGRect] {
        let count = max(1, columns)
        let cell = max(0, (width - CGFloat(count - 1) * spacing) / CGFloat(count))
        var frames = [CGRect](repeating: .zero, count: full.count)
        var row: [Int] = [], used = 0, y: CGFloat = 0
        func finish() {
            guard !row.isEmpty else { return }
            let rowHeight = row.map { frames[$0].height }.max() ?? 0
            for index in row { frames[index].origin.y = y; frames[index].size.height = rowHeight }
            y += rowHeight + spacing
            row = []; used = 0
        }
        for index in full.indices {
            let span = full[index] ? count : 1
            if used + span > count { finish() }
            let itemWidth = cell * CGFloat(span) + spacing * CGFloat(span - 1)
            frames[index] = CGRect(x: CGFloat(used) * (cell + spacing), y: y, width: itemWidth, height: height(index, itemWidth))
            row.append(index); used += span
            if used == count { finish() }
        }
        finish()
        return frames
    }
    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        Self.frames(width: width, columns: Self.columnCount(width: width, preferred: columns), spacing: spacing,
                    full: subviews.map { $0[DashboardFullWidthKey.self] }) {
            subviews[$0].sizeThatFits(ProposedViewSize(width: $1, height: nil)).height
        }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 1024
        return CGSize(width: width, height: frames(width, subviews).map(\.maxY).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, frame) in frames(bounds.width, subviews).enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                  anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

struct DashboardLayoutButton: View {
    @ObservedObject var model: DashboardLayoutModel
    var body: some View {
        Button { model.editing.toggle() } label: {
            Label(L10n.tr(model.editing ? "完成布局" : "编辑布局"), systemImage: model.editing ? "checkmark" : "rectangle.3.group")
        }.disabled(!model.canEdit)
    }
}

struct DashboardWorkspace<Content: View>: View {
    @ObservedObject var model: DashboardLayoutModel
    let cards: [DashboardCardDescriptor]
    @ViewBuilder var content: (String) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: model.state.compact ? 12 : 20) {
            if let notice = model.notice {
                Text(notice).foregroundStyle(MacoPalette.warning)
                Button(L10n.tr("恢复默认布局")) { model.reset() }
            }
            if model.editing { editor }
            if model.visible.isEmpty {
                MacoEmptyState(title: "没有显示的卡片", detail: "进入编辑布局，选择要显示的卡片。", symbol: "rectangle.3.group").macoCard()
            }
            DashboardGrid(columns: model.state.columns, spacing: model.state.compact ? 12 : 20) {
                ForEach(model.visible) { card in
                    VStack(alignment: .leading, spacing: 8) {
                        if model.editing { controls(card) }
                        content(card.id).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .overlay {
                        if model.editing { RoundedRectangle(cornerRadius: 22).strokeBorder(MacoPalette.accent.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [5, 4])).allowsHitTesting(false) }
                    }
                    .dropDestination(for: String.self) { items, _ in
                        guard items.count == 1, let payload = items.first else { return false }
                        return model.acceptDrop(payload, before: card.id)
                    }
                    .layoutValue(key: DashboardFullWidthKey.self, value: model.state.fullWidth.contains(card.id))
                }
            }
            .animation(reduceMotion || !model.editing ? nil : .easeInOut(duration: 0.18), value: model.state)
        }
        .onAppear { model.reconcile(cards) }
        .onChange(of: cards) { model.reconcile($0) }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("拖动卡片标题调整顺序，也可使用前后移动按钮。布局自动保存在本机。"))
                .font(.callout).foregroundStyle(MacoPalette.secondary)
            MacoFlowLayout(spacing: 12) {
                Picker(L10n.tr("布局列数"), selection: Binding(get: { model.state.columns }, set: model.setColumns)) {
                    Text(L10n.tr("单列")).tag(1); Text(L10n.tr("双列")).tag(2); Text(L10n.tr("三列")).tag(3)
                }.pickerStyle(.segmented).frame(width: 220)
                Toggle(L10n.tr("紧凑间距"), isOn: Binding(get: { model.state.compact }, set: model.setCompact)).toggleStyle(.checkbox)
                Button(L10n.tr("恢复默认布局")) { model.reset() }
            }
            if !model.hidden.isEmpty {
                Text(L10n.tr("已隐藏的卡片")).font(.caption).foregroundStyle(MacoPalette.secondary)
                MacoFlowLayout(spacing: 8) {
                    ForEach(model.hidden) { card in
                        Button { model.setHidden(card.id, false) } label: { Label(card.title, systemImage: "plus") }
                            .accessibilityLabel(L10n.tr("显示卡片") + " · " + card.title)
                    }
                }
            }
        }.macoCard(padding: 16)
    }
    private func controls(_ card: DashboardCardDescriptor) -> some View {
        MacoFlowLayout(spacing: 6) {
            Label(card.title, systemImage: "line.3.horizontal")
                .font(.caption.weight(.medium)).padding(7).contentShape(Rectangle())
                .draggable(model.dragPayload(card.id))
                .help(L10n.tr("拖动调整顺序"))
            Button { model.move(card.id, by: -1) } label: { Image(systemName: "arrow.up") }
                .disabled(model.visible.first?.id == card.id).accessibilityLabel(L10n.tr("前移卡片") + " · " + card.title)
            Button { model.move(card.id, by: 1) } label: { Image(systemName: "arrow.down") }
                .disabled(model.visible.last?.id == card.id).accessibilityLabel(L10n.tr("后移卡片") + " · " + card.title)
            Button { model.setFullWidth(card.id, !model.state.fullWidth.contains(card.id)) } label: {
                Label(L10n.tr(model.state.fullWidth.contains(card.id) ? "普通宽度" : "整行宽度"), systemImage: "arrow.left.and.right")
            }.accessibilityLabel(L10n.tr("切换卡片宽度") + " · " + card.title)
            Button { model.setHidden(card.id, true) } label: { Image(systemName: "eye.slash") }
                .accessibilityLabel(L10n.tr("隐藏卡片") + " · " + card.title)
        }.controlSize(.small).padding(8)
    }
}
