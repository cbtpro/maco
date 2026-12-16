import Combine
import Foundation

struct DashboardCardDescriptor: Identifiable, Equatable {
    let id: String
    let title: String
    var fullWidth = false
}

struct DashboardLayoutState: Codable, Equatable {
    var version = 1
    var order: [String] = []
    var hidden: Set<String> = []
    var fullWidth: Set<String> = []
    var columns = 2
    var compact = false

    var isValid: Bool {
        version == 1 && (1...3).contains(columns) && order.count <= 512 &&
        Set(order).count == order.count && hidden.isSubset(of: Set(order)) &&
        fullWidth.isSubset(of: Set(order)) && order.allSatisfy { !$0.isEmpty && $0.utf8.count <= 1024 }
    }
}

/// Presentation preferences only. Sampling, authorization and task state never enter this store.
@MainActor
final class DashboardLayoutModel: ObservableObject {
    @Published private(set) var state = DashboardLayoutState()
    @Published var editing = false
    @Published private(set) var notice: String?
    @Published private(set) var catalog: [DashboardCardDescriptor] = []
    private let defaults: UserDefaults
    let key: String
    private let dragSession = UUID().uuidString
    var canEdit: Bool { notice == nil }

    init(page: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = "maco.dashboard.\(page).v1"
        if let data = defaults.data(forKey: key) {
            if data.count <= 128 * 1024, let decoded = try? JSONDecoder().decode(DashboardLayoutState.self, from: data), decoded.isValid {
                state = decoded
            } else {
                notice = L10n.tr("布局设置无法读取，原设置已保留。恢复默认布局后可重新保存。")
            }
        }
    }

    var visible: [DashboardCardDescriptor] { ordered.filter { !state.hidden.contains($0.id) } }
    var hidden: [DashboardCardDescriptor] { ordered.filter { state.hidden.contains($0.id) } }
    private var ordered: [DashboardCardDescriptor] {
        let byID = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return state.order.compactMap { byID[$0] }
    }

    func reconcile(_ cards: [DashboardCardDescriptor]) {
        guard catalog != cards else { return }
        catalog = cards
        var next = state
        for (index, card) in cards.enumerated() where !next.order.contains(card.id) {
            let successor = cards.dropFirst(index + 1).first { next.order.contains($0.id) }
            let position = successor.flatMap { next.order.firstIndex(of: $0.id) } ?? next.order.endIndex
            next.order.insert(card.id, at: position)
            if card.fullWidth { next.fullWidth.insert(card.id) }
        }
        // Retain absent disk IDs so eject/reconnect does not discard customization.
        if next != state { state = next; save() }
    }

    func setHidden(_ id: String, _ hidden: Bool) {
        guard canEdit, catalog.contains(where: { $0.id == id }) else { return }
        var next = state
        if hidden { next.hidden.insert(id) } else { next.hidden.remove(id) }
        apply(next)
    }
    func setFullWidth(_ id: String, _ full: Bool) {
        guard canEdit, catalog.contains(where: { $0.id == id }) else { return }
        var next = state
        if full { next.fullWidth.insert(id) } else { next.fullWidth.remove(id) }
        apply(next)
    }
    func setColumns(_ value: Int) { var next = state; next.columns = value; apply(next) }
    func setCompact(_ value: Bool) { var next = state; next.compact = value; apply(next) }
    func move(_ id: String, by offset: Int) {
        let ids = visible.map(\.id)
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + offset),
              let from = state.order.firstIndex(of: id), let to = state.order.firstIndex(of: ids[index + offset]) else { return }
        var next = state
        next.order.swapAt(from, to)
        apply(next)
    }
    func move(_ id: String, before target: String) {
        guard id != target, visible.contains(where: { $0.id == id }), visible.contains(where: { $0.id == target }) else { return }
        var next = state
        next.order.removeAll { $0 == id }
        guard let index = next.order.firstIndex(of: target) else { return }
        next.order.insert(id, at: index)
        apply(next)
    }
    func dragPayload(_ id: String) -> String { dragSession + ":" + id }
    func acceptDrop(_ payload: String, before target: String) -> Bool {
        guard editing, canEdit, payload.hasPrefix(dragSession + ":") else { return false }
        let id = String(payload.dropFirst(dragSession.count + 1))
        guard visible.contains(where: { $0.id == id }), id != target else { return false }
        move(id, before: target)
        return true
    }
    func reset() {
        notice = nil
        state = DashboardLayoutState(order: catalog.map(\.id), fullWidth: Set(catalog.filter(\.fullWidth).map(\.id)))
        save()
    }
    private func apply(_ next: DashboardLayoutState) {
        guard canEdit, next.isValid, next != state else { return }
        state = next
        save()
    }
    private func save() {
        guard canEdit, state.isValid, let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: key)
    }
}
