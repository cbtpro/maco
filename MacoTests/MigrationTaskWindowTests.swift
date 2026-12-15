import AppKit
import XCTest
@testable import Maco

@MainActor
final class MigrationTaskWindowTests: XCTestCase {
    private var root: URL!
    private var model: StorageMigrationViewModel!
    private var controller: MigrationTaskWindowController!
    private var source: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("task-window-fixture-" + UUID().uuidString)
        let parent = root.appendingPathComponent("internal")
        source = parent.appendingPathComponent("data")
        let target = root.appendingPathComponent("external")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("keep fixture data".utf8).write(to: source.appendingPathComponent("payload"))
        let candidate = MigrationCandidate(profile: .generic, application: .init(name: "Fixture", bundleIdentifier: "fixture.app", path: ""),
            sourcePath: source.path, resolvedDataPath: source.path, state: .ready, estimatedBytes: 17, estimateIsPartial: false)
        let scope = root.path + "/"
        let engine = MigrationEngine(volumes: TaskWindowVolumes(internalRoot: parent.path), access: TaskWindowAccess(),
            journal: MigrationJournal(directory: root.appendingPathComponent("journal")), applications: TaskWindowApplications(),
            sourceAllowed: { $0.path.hasPrefix(scope) }, budgetFactory: { MigrationWorkBudget.testing(cancel: $0.check) })
        model = StorageMigrationViewModel(engine: engine, discovery: TaskWindowDiscovery(candidate: candidate),
            authorization: .init(resolve: { .init(path: $0.path, bookmark: nil) }),
            discoverDisks: { [.init(id: "target", name: "Fixture", path: target.path, available: 100_000_000_000, fileSystem: "apfs")] })
        controller = MigrationTaskWindowController(storage: model, manageDock: false)
    }
    override func tearDownWithError() throws {
        model?.cancel(); controller?.close()
        controller = nil; model = nil
        if let root { try FileManager.default.removeItem(at: root) }
    }
    private func settle() async throws {
        for _ in 0..<500 {
            if !model.isBusy && !model.isScanning { try await Task.sleep(nanoseconds: 20_000_000); return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Fixture operation timed out")
    }
    private func prepare() async throws {
        model.scan(); try await settle()
        model.select(try XCTUnwrap(model.candidates.first))
        model.transferMethod = .direct
        model.prepare(commonOnly: true); try await settle()
        XCTAssertNotNil(model.plan)
    }
    func testTaskUsesIndependentResizableWindowAndLocksOnlyDiskManagement() async throws {
        model.scan(); try await settle()
        let modalBefore = NSApp.modalWindow
        controller.showSetup(advanced: false)
        let task = try XCTUnwrap(controller.window)
        XCTAssertTrue(task.isVisible)
        XCTAssertFalse(task.isSheet)
        XCTAssertNil(task.sheetParent)
        XCTAssertTrue(NSApp.modalWindow === modalBefore)
        XCTAssertTrue(task.styleMask.contains([.resizable, .miniaturizable]))
        XCTAssertTrue(controller.diskManagementLocked)
        XCTAssertFalse(model.canChangeCandidateSelection)
        // App navigation is independent of the task window and its session lifetime.
        let app = AppCoordinator(); app.selection = .calendar
        XCTAssertEqual(app.selection, .calendar)
        XCTAssertTrue(controller.hasSession)
        controller.close()
        XCTAssertFalse(controller.hasSession)
        XCTAssertFalse(model.taskWindowSessionActive)
        XCTAssertFalse(controller.diskManagementLocked)
        XCTAssertTrue(model.canChangeCandidateSelection)
    }
    func testReopeningExistingTaskKeepsWindowAndReviewState() async throws {
        try await prepare()
        controller.showSetup(advanced: false); controller.openReview()
        let window = try XCTUnwrap(controller.window)
        let review = try XCTUnwrap(controller.review)
        review.next(currentRevision: model.reviewRevision, checking: false)
        XCTAssertEqual(review.step, .strategy)
        controller.showSetup(advanced: true)
        XCTAssertTrue(window === controller.window)
        XCTAssertTrue(review === controller.review)
        XCTAssertEqual(review.step, .strategy)
        XCTAssertFalse(model.advanced)
    }
    func testReviewUpdatesWhileMainStoragePageIsAbsent() async throws {
        try await prepare()
        controller.showSetup(advanced: false); controller.openReview()
        let original = try XCTUnwrap(controller.review)
        let revision = original.revision
        model.updateTransfer(method: .direct, volume: .mib256)
        try await settle()
        XCTAssertTrue(original === controller.review)
        XCTAssertNotEqual(original.revision, revision)
        XCTAssertEqual(original.revision, model.reviewRevision)
        XCTAssertEqual(original.items.first?.archiveVolume, .mib256)
    }
    func testClosingPausedMigrationHidesWithoutCancellingAndCanBeReopened() async throws {
        try await prepare()
        controller.showOperation()
        let window = try XCTUnwrap(controller.window)
        model.migrate(); model.togglePause()
        XCTAssertTrue(model.isTransferring)
        XCTAssertTrue(model.isPaused)
        XCTAssertEqual(controller.dockBadgeLabel, L10n.tr("已暂停"))
        controller.close()
        XCTAssertTrue(controller.hasSession)
        XCTAssertTrue(model.taskWindowSessionActive)
        XCTAssertTrue(model.isBusy)
        XCTAssertTrue(model.isPaused)
        XCTAssertFalse(window.isVisible)
        controller.showCurrent()
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(controller.window === window)
        model.cancel(); try await settle()
        XCTAssertFalse(model.isTransferring)
        XCTAssertFalse(model.isBusy)
        XCTAssertTrue(controller.hasSession, "Keep the result available after cancellation")
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("payload")), Data("keep fixture data".utf8))
        controller.close()
        XCTAssertFalse(controller.hasSession)
        XCTAssertNil(controller.dockBadgeLabel)
    }
    func testCheckpointOperationAutomaticallyGetsTaskWindow() async throws {
        try await prepare()
        XCTAssertFalse(controller.hasSession)
        model.migrate()
        try await settle()
        XCTAssertTrue(controller.hasSession)
        XCTAssertEqual(controller.page, .operation)
        XCTAssertFalse(try XCTUnwrap(controller.window).isSheet)
        XCTAssertEqual(model.active?.phase, .completed)
        XCTAssertFalse(model.isTransferring)
    }
    func testSavedValidationResultCanBeViewedWithoutApprovingCleanupOrStartingWork() async throws {
        try await prepare()
        var record = MigrationRecord(id: UUID(), request: try XCTUnwrap(model.plan).request, sourceVolumeID: "source", targetVolumeID: "target", createdAt: Date(), phase: .completed)
        record.awaitingApplicationValidation = true
        record.message = "Validate the application before cleanup"
        controller.showOperation(); model.showResult(record)
        XCTAssertEqual(model.active?.id, record.id)
        XCTAssertTrue(model.active?.awaitingApplicationValidation == true)
        XCTAssertFalse(model.active?.originalRemoved == true)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(controller.workInFlight)
        XCTAssertFalse(model.isTransferring)
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("payload")), Data("keep fixture data".utf8))
    }
    func testCleanupPreflightFailureRetainsRecordAndContinuationAction() async throws {
        try await prepare()
        var record = MigrationRecord(id: UUID(), request: try XCTUnwrap(model.plan).request, sourceVolumeID: "source", targetVolumeID: "target", createdAt: Date(), phase: .completed)
        record.originalCleanupStarted = true
        try MigrationJournal(directory: root.appendingPathComponent("journal")).save(record)
        // The fixture deliberately has no redirected source: validation fails before any progress event.
        model.resume(record)
        try await settle()
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.active?.id, record.id)
        XCTAssertTrue(MigrationExecutionResult(record: model.active, error: model.errorMessage).canResumeCleanup)
        XCTAssertFalse(model.isBusy)
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("payload")), Data("keep fixture data".utf8))
    }

    func testRestoreReviewIsRetainedInWindowInsteadOfStoragePage() async throws {
        try await prepare()
        let plan = try XCTUnwrap(model.plan)
        let record = MigrationRecord(id: UUID(), request: plan.request, sourceVolumeID: "source", targetVolumeID: "target", createdAt: Date(), phase: .completed)
        controller.showRestore(record)
        let review = try XCTUnwrap(controller.restoreReview)
        let window = try XCTUnwrap(controller.window)
        controller.showCurrent()
        XCTAssertTrue(review === controller.restoreReview)
        XCTAssertTrue(window === controller.window)
        XCTAssertEqual(controller.page, .restore)
        XCTAssertFalse(window.isSheet)
        XCTAssertTrue(controller.diskManagementLocked)
    }
}

private struct TaskWindowAccess: DirectoryAccessProviding {
    func access(_ location: DirectoryLocation) throws -> () -> Void { {} }
}
private struct TaskWindowVolumes: VolumeInspecting {
    let internalRoot: String
    func volume(at url: URL) throws -> DiskVolume {
        let internalDisk = url.path.hasPrefix(internalRoot)
        return .init(id: internalDisk ? "source" : "target", isInternal: internalDisk, isLocal: true, isReadOnly: false,
            supportsLinks: true, available: 100_000_000_000, fileSystem: "apfs")
    }
}
@MainActor
private struct TaskWindowApplications: MigrationApplicationControlling {
    func quit(_ application: MigrationApplication) async throws { }
    func isRunning(_ application: MigrationApplication) -> Bool { false }
}
@MainActor
private struct TaskWindowDiscovery: MigrationDiscovering {
    let candidate: MigrationCandidate
    func scan() async throws -> [MigrationCandidate] { [candidate] }
}
