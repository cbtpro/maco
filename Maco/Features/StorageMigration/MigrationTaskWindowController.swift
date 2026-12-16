import AppKit
import Combine
import SwiftUI

/// Owns the task and its ordinary document-style window independently of navigation.
@MainActor
final class MigrationTaskWindowController: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = MigrationTaskWindowController(storage: .shared)
    enum Page { case setup, review, restore, operation }
    @Published private(set) var hasSession = false
    @Published private(set) var page: Page = .setup
    @Published private(set) var review: MigrationReviewModel?
    @Published private(set) var restoreReview: MigrationRestoreReviewModel?
    let storage: StorageMigrationViewModel
    private(set) var window: NSWindow?
    private let manageDock: Bool
    private var previousActivation: NSApplication.ActivationPolicy?
    private var subscriptions = Set<AnyCancellable>()
    private var restoreSubscription: AnyCancellable?

    init(storage: StorageMigrationViewModel, manageDock: Bool = true) {
        self.storage = storage; self.manageDock = manageDock
        super.init()
        storage.$reviewRevision.compactMap { $0 }.receive(on: RunLoop.main).sink { [weak self] revision in
            guard let self, self.hasSession, self.page == .review, !self.storage.reviewItems.isEmpty else { return }
            self.review?.update(items: self.storage.reviewItems, revision: revision)
        }.store(in: &subscriptions)
        storage.$externalSDKRestore.compactMap { $0 }.receive(on: RunLoop.main).sink { [weak self] record in
            self?.showRestore(record)
        }.store(in: &subscriptions)
        storage.$isTransferring.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] transferring in
            guard let self else { return }
            if transferring && !self.hasSession { self.showOperation() }
            self.updateDock()
        }.store(in: &subscriptions)
        storage.$isBusy.combineLatest(storage.$isPaused).receive(on: RunLoop.main).sink { [weak self] _ in self?.updateDock() }
            .store(in: &subscriptions)
        storage.processInspection.$checking.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateDock() }
            .store(in: &subscriptions)
        storage.progressState.$value.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateDock() }
            .store(in: &subscriptions)
    }
    var workInFlight: Bool { storage.isBusy || storage.isTransferring || storage.processInspection.checking || restoreReview?.checking == true }
    var diskManagementLocked: Bool { hasSession || storage.isBusy || storage.preparingExternalSDK || storage.isCleaningArchives || WebFileOperations.shared.hasActiveJob }

    func showSetup(advanced: Bool) {
        guard !hasSession else { showCurrent(); return }
        guard !storage.isBusy else { return }
        storage.advanced = advanced; storage.errorMessage = nil
        review = nil; restoreReview = nil; page = .setup
        present()
    }
    func openReview() {
        guard hasSession, !storage.isBusy, !storage.reviewDraftItems.isEmpty else { return }
        let value = MigrationReviewModel(items: storage.reviewDraftItems, revision: storage.reviewRevision ?? UUID(), checked: storage.plan != nil)
        value.method = storage.transferMethod; value.archiveVolume = storage.archiveVolume
        review = value; page = .review
    }
    func showRestore(_ record: MigrationRecord) {
        guard !hasSession else { showCurrent(); return }
        guard !storage.isBusy else { return }
        storage.errorMessage = nil
        review = nil; restoreReview = MigrationRestoreReviewModel(record: record); page = .restore
        restoreSubscription = restoreReview?.$checking.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateDock() }
        present()
    }
    func showOperation() {
        if !hasSession {
            review = nil; restoreReview = nil; page = .operation
            present()
        } else { showCurrent() }
    }
    @objc func showCurrent() {
        guard hasSession else { return }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        if let window { MacoWindowLayout.recoverIfNeeded(window) }
        window?.makeKeyAndOrderFront(nil)
        if manageDock { NSApp.activate(ignoringOtherApps: true) }
        updateDock()
    }
    func close() { window?.performClose(nil) }

    private func present() {
        hasSession = true
        storage.setTaskWindowSessionActive(true)
        storage.setReviewPresented(true)
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1260, height: 850),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = L10n.tr("迁移与恢复任务")
            window.identifier = NSUserInterfaceItemIdentifier("maco.migration.task")
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: MigrationTaskWindowView(controller: self).environment(\.locale, L10n.locale).macoTheme())
            MacoWindowLayout.configure(window, autosaveName: "MacoMigrationTaskWindow", minimumContentSize: NSSize(width: 760, height: 590))
            self.window = window
        }
        if manageDock {
            previousActivation = NSApp.activationPolicy()
            _ = NSApp.setActivationPolicy(.regular)
        }
        showCurrent()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if workInFlight {
            sender.orderOut(nil)
            MigrationLog.shared.write("task_window.hidden", fields: ["working": true])
            return false
        }
        return true
    }
    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
        hasSession = false; review = nil; restoreReview = nil; restoreSubscription = nil
        storage.processInspection.reset()
        storage.setTaskWindowSessionActive(false)
        storage.setReviewPresented(false)
        storage.errorMessage = nil
        if manageDock {
            NSApp.dockTile.badgeLabel = nil
            if let previousActivation, previousActivation != .regular { _ = NSApp.setActivationPolicy(previousActivation) }
        }
        previousActivation = nil
        MigrationLog.shared.write("task_window.closed")
    }
    var dockBadgeLabel: String? {
        guard hasSession else { return nil }
        if storage.isPaused { return L10n.tr("已暂停") }
        if storage.isTransferring, let current = storage.progressState.value?.overallFraction, current.isFinite {
            let fraction = storage.batchQueue.count > 1
                ? MigrationBatchSnapshot.fraction(items: storage.batchQueue, phase: storage.batchPhase, current: current) : current
            return "\(Int(max(0, min(1, fraction)) * 100))%"
        }
        let text = storage.isTransferring ? "执行中" : workInFlight ? "检查中" : storage.errorMessage != nil ? "等待处理" : "任务"
        return L10n.tr(text)
    }
    private func updateDock() {
        guard manageDock else { return }
        NSApp.dockTile.badgeLabel = dockBadgeLabel
    }

}

struct MigrationTaskWindowView: View {
    @ObservedObject var controller: MigrationTaskWindowController
    var body: some View {
        DebugComponentBoundary("MigrationTaskWindowView") {
            VStack(spacing: 0) {
                Group {
                switch controller.page {
                case .setup: MigrationSetupView(model: controller.storage, openReview: controller.openReview, close: controller.close)
                case .review:
                    if let review = controller.review {
                        MigrationReviewSheet(storage: controller.storage, review: review, close: controller.close)
                    }
                case .restore:
                    if let review = controller.restoreReview {
                        MigrationRestoreSheet(storage: controller.storage, review: review, close: controller.close)
                    }
                case .operation:
                    MigrationOperationWindowContent(storage: controller.storage, close: controller.close)
                }
                }
                Text(L10n.tr("执行中关闭窗口只会隐藏任务，可从 Dock 或菜单栏重新打开。"))
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.vertical, 8).background(MacoPalette.surface)
            }
        }
    }
}

struct MigrationOperationWindowContent: View {
    @ObservedObject var storage: StorageMigrationViewModel
    let close: () -> Void
    var body: some View {
        DebugComponentBoundary("MigrationOperationWindowContent") {
            VStack(alignment: .leading, spacing: 14) {
                if storage.isBusy {
                    MigrationExecutionPanel(storage: storage,
                        restoring: storage.active.map { [.restoring, .restoreRecoveryRequired, .restored, .rollingBack].contains($0.phase) } ?? false)
                } else { MigrationResultPage(storage: storage, close: close, recheck: nil) }
            }.padding(20).frame(minWidth: 680, idealWidth: 1180, minHeight: 560, idealHeight: 760)
        }
    }
}
