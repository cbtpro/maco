import Darwin
import Foundation
import XCTest
@testable import Maco

@MainActor
final class StorageMigrationTests: XCTestCase {
    func testProcessUsageErrorsStayInlineWhileOtherErrorsStillAlert() {
        let model = StorageMigrationViewModel()
        let message = L10n.format(MigrationProcessPolicy.busyMessageKey, "node")
        model.errorMessage = message
        XCTAssertEqual(model.inlineProcessNotice, message)
        XCTAssertFalse(model.shouldPresentErrorAlert)
        model.errorMessage = "Node validation failed"
        XCTAssertNil(model.inlineProcessNotice)
        XCTAssertTrue(model.shouldPresentErrorAlert)
        model.errorMessage = nil
        XCTAssertFalse(model.shouldPresentErrorAlert)
    }
    private var root: URL!
    private var sourceParent: URL!
    private var target: URL!
    private var request: MigrationRequest!
    private var journal: MigrationJournal!
    private var volumes: MigrationTestVolumes!
    private var applications: MigrationTestApplications!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("maco-migration-tests-" + UUID().uuidString)
        sourceParent = root.appendingPathComponent("internal", isDirectory: true)
        target = root.appendingPathComponent("external", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceParent.appendingPathComponent("AppData/nested"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("valuable data".utf8).write(to: sourceParent.appendingPathComponent("AppData/nested/database"))
        try Data().write(to: sourceParent.appendingPathComponent("AppData/empty"))
        request = MigrationRequest(application: .init(name: "Fixture", bundleIdentifier: "com.example.migration-fixture", path: root.appendingPathComponent("Fixture.app").path),
                                   sourceParent: .init(path: sourceParent.path, bookmark: nil), directoryName: "AppData",
                                   targetRoot: .init(path: target.path, bookmark: nil))
        journal = MigrationJournal(directory: root.appendingPathComponent("journal"))
        volumes = MigrationTestVolumes(internalRoot: sourceParent)
        applications = MigrationTestApplications()
    }
    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    func testBackgroundDiskSyncUsesFixedRootsAndPreservesFiles() async throws {
        let record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .copying)
        for (operation, directory): (MigrationBackgroundJob.Operation, URL) in [(.syncBackup, record.backup), (.syncData, record.destination), (.syncRestore, record.restoreStaging)] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("payload")
            try Data("durable".utf8).write(to: file)
            var updates = 0, lastCount = 0
            _ = try await MigrationBackgroundWorker.run(operation, target: request.targetRoot, record: record,
                budget: .testing(), progress: { _, count in
                    XCTAssertGreaterThanOrEqual(count, lastCount)
                    XCTAssertLessThanOrEqual(count, 1)
                    lastCount = count; updates += 1
                }, check: {})
            XCTAssertGreaterThan(updates, 0)
            XCTAssertEqual(lastCount, 1)
            XCTAssertEqual(try Data(contentsOf: file), Data("durable".utf8))
        }
        XCTAssertThrowsError(try MigrationDurability.backgroundTree(.measure, record: record, budget: .testing(), progress: { _, _ in }, check: {}))
        XCTAssertThrowsError(try MigrationDurability.backgroundTree(.syncData, record: record, budget: .testing(), progress: { _, _ in }, check: { throw CancellationError() }))
    }

    func testBackgroundDiskSyncRejectsSubstitutedTransactionDirectory() throws {
        let record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .copying)
        try FileManager.default.createDirectory(at: record.transaction, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: record.backup, withDestinationURL: request.source)
        XCTAssertThrowsError(try MigrationDurability.backgroundTree(.syncBackup, record: record, budget: .testing(), progress: { _, _ in }, check: {}))
        XCTAssertEqual(try content(request.source), "valuable data")
    }

    func testFailedResidueRecyclesTransactionAndArchivesJournal() async throws {
        let record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .rolledBack)
        try journal.save(record)
        try FileManager.default.createDirectory(at: record.backup, withIntermediateDirectories: true)
        let trash = root.appendingPathComponent("fixture-trash")
        let cleaned = try await engine().cleanFailedResidue(record, recycle: { try FileManager.default.moveItem(at: $0, to: trash) })
        XCTAssertTrue(cleaned)
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash.path))
        XCTAssertTrue(try journal.records().isEmpty)
        XCTAssertEqual(try journal.archivedFailure(record.id)?.id, record.id)
        XCTAssertNil(try journal.archivedFailure(UUID()))
        XCTAssertEqual(try content(request.source), "valuable data")
    }

    func testFailedResidueMayBeSupersededByVerifiedLiveLink() async throws {
        let failed = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .rolledBack)
        var live = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .completed)
        live.originalRemoved = true
        try FileManager.default.createDirectory(at: live.transaction, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: request.source, to: live.destination)
        try FileManager.default.createSymbolicLink(at: request.source, withDestinationURL: live.destination)
        try journal.save(failed); try journal.save(live)
        try FileManager.default.createDirectory(at: failed.backup, withIntermediateDirectories: true)
        let trash = root.appendingPathComponent("fixture-trash")
        let cleaned = try await engine().cleanFailedResidue(failed, recycle: { try FileManager.default.moveItem(at: $0, to: trash) })
        XCTAssertTrue(cleaned)
        XCTAssertEqual(try content(request.source), "valuable data")
        XCTAssertEqual(try journal.records().map(\.id), [live.id])
    }

    func testFailedChildResidueUsesVerifiedMigratedParent() async throws {
        let child = MigrationRequest(application: request.application, sourceParent: .init(path: request.source.path, bookmark: nil), directoryName: "nested", targetRoot: request.targetRoot)
        let failed = MigrationRecord(id: UUID(), request: child, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .rolledBack)
        var live = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .completed)
        live.originalRemoved = true
        try FileManager.default.createDirectory(at: live.transaction, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: request.source, to: live.destination)
        try FileManager.default.createSymbolicLink(at: request.source, withDestinationURL: live.destination)
        try journal.save(failed); try journal.save(live)
        try FileManager.default.createDirectory(at: failed.backup, withIntermediateDirectories: true)
        let trash = root.appendingPathComponent("fixture-trash")
        let cleaned = try await engine().cleanFailedResidue(failed, recycle: { try FileManager.default.moveItem(at: $0, to: trash) })
        XCTAssertTrue(cleaned)
        XCTAssertEqual(try content(request.source), "valuable data")
        XCTAssertEqual(try journal.records().map(\.id), [live.id])
    }

    func testFailedResidueTrashFailureRetainsRecordAndData() async throws {
        let record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .rolledBack)
        try journal.save(record)
        try FileManager.default.createDirectory(at: record.backup, withIntermediateDirectories: true)
        do {
            _ = try await engine().cleanFailedResidue(record, recycle: { _ in throw POSIXError(.EACCES) })
            XCTFail("Expected recycle failure")
        } catch {}
        XCTAssertEqual(try journal.records().count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.backup.path))
    }

    func testFailedResiduePreservesStagedOriginal() async throws {
        let record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .rolledBack)
        try journal.save(record)
        try FileManager.default.createDirectory(at: record.original, withIntermediateDirectories: true)
        var recycled = false
        let cleaned = try await engine().cleanFailedResidue(record, recycle: { _ in recycled = true })
        XCTAssertFalse(cleaned); XCTAssertFalse(recycled)
        XCTAssertEqual(try journal.records().count, 1)
    }

    private func engine(checkpoint: @escaping (MigrationRecord.Phase) throws -> Void = { _ in }) -> MigrationEngine {
        let allowed = root.path + "/"
        return MigrationEngine(volumes: volumes, access: MigrationTestAccess(), journal: journal, applications: applications,
                               sourceAllowed: { $0.path.hasPrefix(allowed) }, checkpoint: checkpoint, budgetFactory: { MigrationWorkBudget.testing(cancel: $0.check) })
    }
    private func content(_ url: URL) throws -> String { try String(contentsOf: url.appendingPathComponent("nested/database"), encoding: .utf8) }

    private func batchModel(failAtCopy: Bool = false) throws -> StorageMigrationViewModel {
        applications.allowProfiles = true
        let second = sourceParent.appendingPathComponent("OtherCache")
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try Data("second".utf8).write(to: second.appendingPathComponent("data"))
        let candidates: [MigrationCandidate] = [(.npmCache, request.source), (.nvmCache, second)].map { profile, source in
            .init(profile: profile, application: .init(name: profile.titleKey, bundleIdentifier: profile.bundleIdentifier!, path: ""),
                  sourcePath: source.path, resolvedDataPath: source.path, state: .ready, estimatedBytes: nil, estimateIsPartial: true)
        }
        let worker = engine { phase in if failAtCopy && phase == .copying { throw MigrationFailure("fixture batch failure") } }
        let targetPath = target.path
        return StorageMigrationViewModel(engine: worker, discovery: MigrationBatchFixtureDiscovery(candidates: candidates),
            authorization: .init(resolve: { .init(path: $0.path, bookmark: nil) }),
            discoverDisks: { [.init(id: "external", name: "Fixture", path: targetPath, available: 100_000_000_000, fileSystem: "apfs")] })
    }
    private func waitUntilIdle(_ model: StorageMigrationViewModel) async throws {
        for _ in 0..<1000 {
            if !model.isBusy && !model.isScanning { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Fixture operation did not finish")
    }
    func testBatchPlansAndMigratesTwoDirectoriesSequentially() async throws {
        let model = try batchModel()
        model.scan(); try await waitUntilIdle(model)
        model.setCandidateTableSelection(Set(model.candidates.map(\.id)))
        model.prepare(); try await waitUntilIdle(model)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.batchPlans.count, 2)
        XCTAssertEqual(model.batchQueue.map(\.state), [.ready, .ready])
        XCTAssertEqual(model.candidates.filter { model.capacityStates[$0.id]?.snapshot != nil }.count, 2)
        let reviewRevision = try XCTUnwrap(model.reviewRevision)
        XCTAssertFalse(model.startReviewedMigration(revision: UUID()))
        XCTAssertTrue(model.startReviewedMigration(revision: reviewRevision))
        try await waitUntilIdle(model)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(try journal.records().filter { $0.phase == .completed }.count, 2)
        XCTAssertEqual(model.batchQueue.map(\.state), [.completed, .completed])
        XCTAssertTrue(model.batchQueue.allSatisfy { $0.recordID != nil })
        XCTAssertEqual(model.batchCompleted, 2)
        XCTAssertEqual(try content(request.source), "valuable data")
        XCTAssertEqual(try String(contentsOf: sourceParent.appendingPathComponent("OtherCache/data")), "second")
    }
    func testBatchSelectionSupportsCheckboxesFilteredSelectAllAndClear() async throws {
        let model = try batchModel()
        model.scan(); try await waitUntilIdle(model)
        let npm = try XCTUnwrap(model.candidates.first { $0.profile == .npmCache })
        let nvm = try XCTUnwrap(model.candidates.first { $0.profile == .nvmCache })
        model.toggleBatchCandidate(nvm.id, selected: true)
        model.candidateQuery = "npm"
        model.selectAllVisibleCandidates()
        XCTAssertEqual(Set(model.selectedCandidates.map(\.id)), Set([npm.id, nvm.id]))
        model.toggleBatchCandidate(npm.id, selected: false)
        XCTAssertEqual(model.selectedCandidates.map(\.id), [nvm.id])
        model.candidateQuery = ""
        model.clearCandidateSelection()
        XCTAssertTrue(model.selectedCandidates.isEmpty)
    }
    func testBatchSnapshotKeepsPendingItemsAndDoesNotClaimInterruptedWorkFinished() throws {
        let items: [MigrationBatchItem] = [
            .init(id: "first", title: "First", source: "/first", state: .completed, logicalBytes: 123, capacityEstimated: false),
            .init(id: "current", title: "Current", source: "/current", state: .running, recordID: UUID()),
            .init(id: "next", title: "Next", source: "/next")]
        let data = try JSONEncoder().encode(MigrationBatchSnapshot(phase: .migrating, items: items))
        let restored = try JSONDecoder().decode(MigrationBatchSnapshot.self, from: data).recovered()
        XCTAssertEqual(restored.items.map(\.state), [.completed, .interrupted, .pending])
        XCTAssertEqual(restored.items[1].recordID, items[1].recordID)
        XCTAssertEqual(restored.items[0].logicalBytes, 123)
        XCTAssertNil(restored.items[2].logicalBytes)
        let legacy = try JSONDecoder().decode(MigrationBatchItem.self, from: Data(#"{"id":"old","title":"Old","source":"/old","state":"pending"}"#.utf8))
        XCTAssertNil(legacy.logicalBytes)
        XCTAssertEqual(MigrationBatchSnapshot.knownBytes([nil, 0, 1024]), 1024)
        XCTAssertEqual(MigrationBatchSnapshot.knownBytes([Int64.max, 1]), Int64.max)
        XCTAssertEqual(MigrationBatchSnapshot.fraction(items: items, phase: .migrating, current: 0.5), 0.5, accuracy: 0.001)
        XCTAssertEqual(MigrationBatchSnapshot.fraction(items: restored.items, phase: .finished, current: 1), 1.0 / 3.0, accuracy: 0.001)
    }
    func testBatchWaitsForOriginalCleanupOrVendorActionInsteadOfCountingSuccess() {
        var item = MigrationBatchItem(id: "fixture", title: "Fixture", source: request.source.path)
        var record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .vendorBackupReady)
        item.finish(record)
        XCTAssertEqual(item.state, .attention)
        record.phase = .completed; record.originalRemoved = false
        item.finish(record)
        XCTAssertEqual(item.state, .attention)
        record.originalRemoved = true
        item.finish(record)
        XCTAssertEqual(item.state, .completed)
    }
    func testTransferUpdateReusesMeasurementAndDoesNotRevalidateApplication() async throws {
        let worker = engine()
        let plan = try await worker.prepare(request)
        let validations = applications.validationCount
        try Data(repeating: 7, count: 1_024).write(to: request.source.appendingPathComponent("new-file"))
        var stages: [String] = []
        let updated = try await worker.updateTransfer([plan], method: .direct, archiveVolume: .gib1, progress: { stages.append($0.stage) })
        let value = try XCTUnwrap(updated.first)
        XCTAssertEqual(value.bytes, plan.bytes)
        XCTAssertEqual(value.fileCount, plan.fileCount)
        XCTAssertEqual(value.allocatedBytes, plan.allocatedBytes)
        XCTAssertEqual(value.request.archiveVolume, .gib1)
        XCTAssertEqual(applications.validationCount, validations)
        XCTAssertFalse(stages.contains("正在扫描数据"))
        XCTAssertEqual(applications.quitCount, 0)
        XCTAssertTrue(try journal.records().isEmpty)
    }
    func testTransferUpdateRejectsChangedDiskFormatIdentityAndCancellation() async throws {
        let worker = engine(), plan = try await worker.prepare(request)
        volumes.externalID = "replacement"
        do { _ = try await worker.updateTransfer([plan], method: .direct, archiveVolume: .mib512); XCTFail("Changed disk") } catch { }
        volumes.externalID = "external"; volumes.externalFormat = "exfat"
        do { _ = try await worker.updateTransfer([plan], method: .direct, archiveVolume: .mib512); XCTFail("Changed format") } catch { }
        volumes.externalFormat = "apfs"; volumes.available = 1
        do { _ = try await worker.updateTransfer([plan], method: .direct, archiveVolume: .mib512); XCTFail("Insufficient space") } catch { }
        volumes.available = 1_000_000_000
        let cancelled = MigrationCancellation(); cancelled.cancel()
        do { _ = try await worker.updateTransfer([plan], method: .direct, archiveVolume: .mib512, cancellation: cancelled); XCTFail("Cancelled") } catch is CancellationError { }
    }
    func testSwitchToArchiveChecksComponentButChangingVolumeAndReturningToDirectDoNot() async throws {
        try XCTSkipUnless(MigrationArchiveTransfer.tool != nil)
        let worker = engine(), plan = try await worker.prepare(request)
        var stages: [String] = []
        let compressed = try await worker.updateTransfer([plan], method: .sevenZip, archiveVolume: .mib512, progress: { stages.append($0.stage) })
        XCTAssertTrue(stages.contains("正在检查压缩组件"))
        XCTAssertFalse(stages.contains("正在扫描数据"))
        XCTAssertGreaterThan(try XCTUnwrap(compressed.first).requiredBytes, plan.requiredBytes)
        stages = []
        let resized = try await worker.updateTransfer(compressed, method: .sevenZip, archiveVolume: .gib1, progress: { stages.append($0.stage) })
        XCTAssertFalse(stages.contains("正在检查压缩组件"))
        XCTAssertEqual(resized.first?.requiredBytes, compressed.first?.requiredBytes)
        stages = []
        let direct = try await worker.updateTransfer(resized, method: .direct, archiveVolume: .gib1, progress: { stages.append($0.stage) })
        XCTAssertFalse(stages.contains("正在检查压缩组件"))
        XCTAssertEqual(direct.first?.requiredBytes, plan.requiredBytes)
        XCTAssertEqual(direct.first?.bytes, plan.bytes)
        XCTAssertTrue(try journal.records().isEmpty)
    }
    func testBatchTransferUpdatePreservesCommonResultsAndReplacesRevisionAtomically() async throws {
        let model = try batchModel()
        model.scan(); try await waitUntilIdle(model)
        model.setCandidateTableSelection(Set(model.candidates.map(\.id)))
        XCTAssertEqual(model.reviewDraftItems.count, 2)
        XCTAssertNil(model.plan)
        model.prepare(); try await waitUntilIdle(model)
        let originals = model.batchPlans, revision = try XCTUnwrap(model.reviewRevision)
        model.updateTransfer(method: .direct, volume: .gib1)
        XCTAssertNil(model.reviewRevision)
        XCTAssertFalse(model.startReviewedMigration(revision: revision))
        try await waitUntilIdle(model)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.batchPlans.map(\.bytes), originals.map(\.bytes))
        XCTAssertEqual(model.batchPlans.map(\.request.archiveVolume), [.gib1, .gib1])
        XCTAssertNotEqual(model.reviewRevision, revision)
        XCTAssertTrue(try journal.records().isEmpty)
        volumes.available = try XCTUnwrap(originals.map(\.requiredBytes).max())
        model.updateTransfer(method: .direct, volume: .mib512)
        try await waitUntilIdle(model)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertNil(model.reviewRevision)
        XCTAssertEqual(model.batchPlans.map(\.request.archiveVolume), [.gib1, .gib1])
        XCTAssertNotNil(model.plan)
        model.selectedDiskID = ""
        XCTAssertNil(model.plan)
        XCTAssertTrue(model.batchPlans.isEmpty)
        XCTAssertNil(model.reviewRevision)
    }
    func testCancelledTransferCheckKeepsCommonSnapshotButCannotStartUntilRetry() async throws {
        let model = try batchModel()
        model.scan(); try await waitUntilIdle(model)
        model.setCandidateTableSelection(Set(model.candidates.map(\.id)))
        model.prepare(); try await waitUntilIdle(model)
        let revision = try XCTUnwrap(model.reviewRevision), bytes = model.batchPlans.map(\.bytes)
        model.updateTransfer(method: .sevenZip, volume: .gib1)
        model.cancel()
        try await waitUntilIdle(model)
        XCTAssertNil(model.reviewRevision)
        XCTAssertNotNil(model.plan)
        XCTAssertEqual(model.batchPlans.map(\.bytes), bytes)
        XCTAssertFalse(model.startReviewedMigration(revision: revision))
        model.updateTransfer(method: .direct, volume: .mib512)
        try await waitUntilIdle(model)
        XCTAssertNil(model.errorMessage)
        XCTAssertNotNil(model.reviewRevision)
        XCTAssertNotEqual(model.reviewRevision, revision)
        XCTAssertTrue(try journal.records().isEmpty)
    }
    func testFirstStepCommonCheckDoesNotRequireSelectedArchiveMethod() async throws {
        let model = try batchModel()
        model.scan(); try await waitUntilIdle(model)
        model.setCandidateTableSelection(Set(model.candidates.map(\.id)))
        model.transferMethod = .sevenZip
        model.prepare(commonOnly: true); try await waitUntilIdle(model)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.transferMethod, .sevenZip)
        XCTAssertEqual(model.batchPlans.map(\.request.transferMethod), [.direct, .direct])
        let revision = try XCTUnwrap(model.reviewRevision)
        XCTAssertFalse(model.startReviewedMigration(revision: revision))
    }
    func testBatchFailureStopsBeforeNextDirectory() async throws {
        let model = try batchModel(failAtCopy: true)
        model.scan(); try await waitUntilIdle(model)
        model.setCandidateTableSelection(Set(model.candidates.map(\.id)))
        model.prepare(); try await waitUntilIdle(model)
        XCTAssertEqual(model.batchPlans.count, 2)
        model.migrate(); try await waitUntilIdle(model)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(try journal.records().count, 1)
        XCTAssertEqual(model.batchQueue.map(\.state), [.failed, .pending])
        XCTAssertTrue(model.batchQueue[0].message?.contains("fixture batch failure") == true)
        XCTAssertEqual(model.batchCompleted, 0)
        XCTAssertEqual(try content(request.source), "valuable data")
        let attributes = try FileManager.default.attributesOfItem(atPath: sourceParent.appendingPathComponent("OtherCache").path)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeDirectory)
    }

    func testNewEngineResumesPausedMigrationAtVerifiedPartialFile() async throws {
        var record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .copying)
        record.workProgress = .init(stage: "正在复制运行数据", stageIndex: 5)
        try FileManager.default.createDirectory(at: record.transaction, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: record.source, to: record.backup)
        try FileManager.default.createDirectory(at: record.destination.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data("valua".utf8).write(to: record.destination.appendingPathComponent("nested/database"))
        try journal.save(record); try journal.setPaused(record.id, true)
        XCTAssertTrue(try XCTUnwrap(journal.records().first).isPaused == true)
        let resumed = try await engine().resume(record)
        XCTAssertEqual(resumed.id, record.id)
        XCTAssertEqual(resumed.phase, .completed)
        XCTAssertTrue(resumed.originalRemoved)
        XCTAssertEqual(try content(request.source), "valuable data")
        XCTAssertFalse(try XCTUnwrap(journal.records().first).isPaused == true)
    }

    func testResumeRefusesCorruptedPartialFileWithoutOverwritingIt() throws {
        let output = target.appendingPathComponent("partial")
        try FileManager.default.createDirectory(at: output.appendingPathComponent("nested"), withIntermediateDirectories: true)
        let corrupt = output.appendingPathComponent("nested/database")
        try Data("wrong".utf8).write(to: corrupt)
        let manifest = try MigrationManifest.read(request.source)
        XCTAssertThrowsError(try MigrationFileCopier.copy(request.source, to: output, manifest: manifest, budget: .testing(), resume: true, progress: { _, _ in }, check: {}))
        XCTAssertEqual(try String(contentsOf: corrupt), "wrong")
        XCTAssertEqual(try content(request.source), "valuable data")
    }

    func testResumeValidatesPartialFilesAcrossReadChunkBoundaries() throws {
        let chunk = 1_024 * 1_024
        let payload = Data(repeating: 0xA7, count: chunk * 2 + 17)
        try payload.write(to: request.source.appendingPathComponent("nested/database"))
        let manifest = try MigrationManifest.read(request.source)
        for length in [0, 1, chunk - 1, chunk, chunk + 1, payload.count] {
            let output = target.appendingPathComponent("partial-\(length)")
            try FileManager.default.createDirectory(at: output.appendingPathComponent("nested"), withIntermediateDirectories: true)
            let file = output.appendingPathComponent("nested/database")
            try payload.prefix(length).write(to: file)
            try MigrationFileCopier.copy(request.source, to: output, manifest: manifest, budget: .testing(), resume: true, progress: { _, _ in }, check: {})
            XCTAssertEqual(try Data(contentsOf: file), payload)
        }
    }

    func testResumeRejectsMismatchesAtChunkEdgesAndPreservesPartialBytes() throws {
        let chunk = 1_024 * 1_024
        let payload = Data(repeating: 0xA7, count: chunk * 2 + 17)
        try payload.write(to: request.source.appendingPathComponent("nested/database"))
        let manifest = try MigrationManifest.read(request.source)
        for position in [0, chunk - 1, chunk, payload.count - 1] {
            let output = target.appendingPathComponent("corrupt-\(position)")
            try FileManager.default.createDirectory(at: output.appendingPathComponent("nested"), withIntermediateDirectories: true)
            let file = output.appendingPathComponent("nested/database")
            var corrupt = payload; corrupt[position] = 0x5B
            try corrupt.write(to: file)
            XCTAssertThrowsError(try MigrationFileCopier.copy(request.source, to: output, manifest: manifest, budget: .testing(), resume: true, progress: { _, _ in }, check: {}))
            XCTAssertEqual(try Data(contentsOf: file), corrupt)
            XCTAssertEqual(try Data(contentsOf: request.source.appendingPathComponent("nested/database")), payload)
        }
    }

    func testNewEngineResumesInterruptedRestoreCopy() async throws {
        let worker = engine()
        var record = try await worker.migrate(worker.prepare(request))
        record.phase = .restoring
        try FileManager.default.createDirectory(at: record.restoreStaging.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data("val".utf8).write(to: record.restoreStaging.appendingPathComponent("nested/database"))
        try journal.save(record); try journal.setPaused(record.id, true)
        let restored = try await engine().resume(record)
        XCTAssertEqual(restored.phase, .restored)
        XCTAssertEqual(try content(request.source), "valuable data")
        XCTAssertFalse(try FileManager.default.attributesOfItem(atPath: request.source.path)[.type] as? FileAttributeType == .typeSymbolicLink)
    }

    func testCleanupCanResumeAfterSomeOriginalFilesWereDeleted() async throws {
        applications.allowProfiles = true
        let hf = MigrationRequest(application: .init(name: "HF", bundleIdentifier: "co.huggingface.cache", path: ""), sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.targetRoot, profile: .huggingFaceCache)
        let worker = engine()
        var record = try await worker.migrate(worker.prepare(hf))
        record.originalCleanupStarted = true
        try journal.save(record)
        try FileManager.default.removeItem(at: record.original.appendingPathComponent("empty"))
        let resumed = try await engine().resume(record)
        XCTAssertTrue(resumed.originalRemoved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.original.path))
        XCTAssertEqual(try content(record.source), "valuable data")
    }

    func testCleanupFailurePersistsPartialProgressAndResumesWithoutApplicationReapproval() async throws {
        applications.allowProfiles = true
        let hf = MigrationRequest(application: .init(name: "HF", bundleIdentifier: "co.huggingface.cache", path: ""), sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.targetRoot, profile: .huggingFaceCache)
        let record = try await engine().migrate(engine().prepare(hf))
        var deleting = false
        let originalFile = record.original.appendingPathComponent("nested/database")
        let allowed = root.path + "/"
        let worker = MigrationEngine(volumes: volumes, access: MigrationTestAccess(), journal: journal, applications: applications,
            sourceAllowed: { $0.path.hasPrefix(allowed) }, budgetFactory: { cancellation in
                MigrationWorkBudget.testing(cancel: {
                    try cancellation.check()
                    if deleting && !FileManager.default.fileExists(atPath: originalFile.path) { throw MigrationFailure("Injected cleanup stop") }
                })
            })
        do {
            _ = try await worker.confirmApplicationValidation(record, progress: { value in
                if value.workProgress?.stage == "正在释放内置空间" { deleting = true }
            })
            XCTFail("Cleanup must stop on the injected failure")
        } catch { XCTAssertEqual(error.localizedDescription, "Injected cleanup stop") }
        let failed = try XCTUnwrap(journal.records().first { $0.id == record.id })
        XCTAssertTrue(failed.originalCleanupStarted == true)
        XCTAssertFalse(failed.awaitingApplicationValidation == true)
        XCTAssertFalse(failed.originalRemoved)
        XCTAssertEqual(failed.message, "Injected cleanup stop")
        XCTAssertGreaterThan(failed.workProgress?.completedFiles ?? 0, 0)
        XCTAssertEqual(failed.workProgress?.resolvedWorkflow?.nodes.last?.status, .failed)
        let presentation = MigrationExecutionResult(record: failed, error: nil)
        XCTAssertTrue(presentation.canResumeCleanup)
        XCTAssertFalse(presentation.requiresRecheck)
        let resumed = try await engine().resume(failed)
        XCTAssertTrue(resumed.originalRemoved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: resumed.original.path))
        XCTAssertEqual(try content(resumed.source), "valuable data")
    }

    func testSevenZipResumeRestartsIncompleteArchiveAndKeepsInterruptedParts() async throws {
        guard MigrationArchiveTransfer.tool != nil else { throw XCTSkip("7z not bundled") }
        let archiveRequest = MigrationRequest(application: request.application, sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.targetRoot, transferMethod: .sevenZip)
        let record = MigrationRecord(id: UUID(), request: archiveRequest, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .backingUp)
        try FileManager.default.createDirectory(at: record.archiveDirectory, withIntermediateDirectories: true)
        try Data("interrupted archive".utf8).write(to: record.archiveBase.appendingPathExtension("001"))
        try journal.save(record); try journal.setPaused(record.id, true)
        let resumed = try await engine().resume(record)
        XCTAssertEqual(resumed.phase, .completed)
        XCTAssertEqual(try content(request.source), "valuable data")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: record.archiveDirectory.path).contains { $0.hasPrefix("interrupted-archive-") })
    }

    func testCopyCreatesRootBeforePunctuationNamedChildren() throws {
        try Data("important".utf8).write(to: request.source.appendingPathComponent("!data"))
        let manifest = try MigrationManifest.read(request.source)
        let output = target.appendingPathComponent("copy")
        try MigrationFileCopier.copy(request.source, to: output, manifest: manifest, budget: .testing(), progress: { _, _ in }, check: {})
        try manifest.verify(output, budget: .testing(), progress: { _, _ in }, check: {})
    }

    func testExplicitCacheCleanupOnlyRemovesAllowlistedNpmContent() async throws {
        applications.allowProfiles = true
        let source = request.source
        for name in ["_cacache", "_npx"] {
            try FileManager.default.createDirectory(at: source.appendingPathComponent(name), withIntermediateDirectories: true)
            try Data("disposable".utf8).write(to: source.appendingPathComponent(name + "/package"))
        }
        let selected = MigrationRequest(application: .init(name: "npm", bundleIdentifier: "org.npmjs.npm", path: ""), sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.sourceParent, profile: .npmCache)
        try await engine().clearRebuildableCache(selected) { _ in }
        XCTAssertEqual(applications.cachePreparationCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent("_cacache").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent("_npx").path))
        XCTAssertEqual(try content(source), "valuable data")
        XCTAssertNil(MigrationProfile.huggingFaceCache.rebuildableCachePaths)
        XCTAssertNil(MigrationProfile.nvmVersions.rebuildableCachePaths)
        XCTAssertNil(MigrationProfile.androidSDK.rebuildableCachePaths)
        XCTAssertNil(MigrationProfile.xcodeArchives.rebuildableCachePaths)
    }

    func testCacheCleanupRejectsLinkedCacheWithoutFollowingItsTarget() async throws {
        applications.allowProfiles = true
        try FileManager.default.createSymbolicLink(atPath: request.source.appendingPathComponent("_cacache").path, withDestinationPath: target.path)
        try Data("external".utf8).write(to: target.appendingPathComponent("keep"))
        let selected = MigrationRequest(application: .init(name: "npm", bundleIdentifier: "org.npmjs.npm", path: ""), sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.sourceParent, profile: .npmCache)
        do { try await engine().clearRebuildableCache(selected) { _ in }; XCTFail("Should reject redirected cache") } catch { }
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("keep").path))
    }

    func testCopyPreservesContentAndMetadataManifest() throws {
        let destination = target.appendingPathComponent("copy")
        let before = try MigrationManifest.read(request.source)
        try FileManager.default.copyItem(at: request.source, to: destination)
        XCTAssertEqual(try MigrationManifest.read(destination), before)
    }

    func testMigrationCompletesWithSlowIOAndUnrelatedCPUInsteadOfThrottleTimeout() async throws {
        try Data(repeating: 7, count: 64 * 1024).write(to: request.source.appendingPathComponent("payload"))
        let allowed = root.path + "/"
        let worker = MigrationEngine(volumes: volumes, access: MigrationTestAccess(), journal: journal, applications: applications,
            sourceAllowed: { $0.path.hasPrefix(allowed) }, budgetFactory: { cancellation in
                let lock = NSLock()
                var clock = 0.0
                var limits = MigrationResourceLimits.balanced
                limits.bytesPerSecond = 1024; limits.entriesPerSecond = 100
                let budget = MigrationWorkBudget(limits: limits, sample: {
                    lock.lock(); let cpu = clock * 2; lock.unlock()
                    return .init(cpuSeconds: cpu, memoryBytes: 0, underPressure: false, critical: false)
                }, now: {
                    lock.lock(); defer { lock.unlock() }; return clock
                }, sleep: { seconds in
                    lock.lock(); clock += seconds; lock.unlock()
                }, cancel: cancellation.check)
                budget.control = cancellation
                return budget
            })
        let plan = try await worker.prepare(request, cancellation: .init())
        let record = try await worker.migrate(plan, cancellation: .init())
        XCTAssertEqual(record.phase, .completed)
        XCTAssertTrue(record.originalRemoved)
        XCTAssertEqual(try content(request.source), "valuable data")
        XCTAssertEqual(try Data(contentsOf: record.backup.appendingPathComponent("payload")), Data(repeating: 7, count: 64 * 1024))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: request.source.path), record.destination.path)
    }

    func testFullMigrationVerifiesBacksUpLinksAndReleasesOriginal() async throws {
        let file = request.source.appendingPathComponent("nested/database")
        let attribute = Array("metadata".utf8)
        let result = attribute.withUnsafeBytes { setxattr(file.path, "com.maco.migration-test", $0.baseAddress, attribute.count, 0, 0) }
        XCTAssertEqual(result, 0)
        try FileManager.default.createSymbolicLink(atPath: request.source.appendingPathComponent("relative-link").path, withDestinationPath: "nested/database")
        let original = try MigrationManifest.read(request.source)
        let worker = engine()
        let plan = try await worker.prepare(request)
        XCTAssertEqual(plan.fileCount, 3)
        XCTAssertGreaterThan(plan.requiredBytes, plan.bytes * 2)
        let record = try await worker.migrate(plan)
        XCTAssertEqual(record.phase, .completed)
        XCTAssertTrue(record.originalRemoved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.original.path))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: record.source.path), record.destination.path)
        XCTAssertEqual(try MigrationManifest.read(record.destination), original)
        XCTAssertEqual(try MigrationManifest.read(record.backup), original)
        XCTAssertEqual(try content(record.source), "valuable data")
        XCTAssertEqual(applications.quitCount, 1)
        XCTAssertEqual(try journal.records().first?.phase, .completed)
    }

    func testFailureAtEveryStageLeavesOriginalDirectoryAndData() async throws {
        for phase in [MigrationRecord.Phase.backingUp, .copying, .switching, .verifying] {
            let worker = engine { current in if current == phase { throw MigrationFailure("Injected failure") } }
            let plan = try await worker.prepare(request)
            do { _ = try await worker.migrate(plan); XCTFail("Expected failure") }
            catch {}
            XCTAssertEqual(try content(request.source), "valuable data", phase.rawValue)
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: request.source.path)[.type] as? FileAttributeType, .typeDirectory)
            XCTAssertEqual(try journal.records().first?.phase, .rolledBack)
        }
    }

    func testCorruptCopyAndSourceMutationAreDetectedBeforeCutover() async throws {
        let journal = self.journal!
        let worker = engine { phase in
            if phase == .copying, let record = try journal.records().first {
                try Data("bad backup".utf8).write(to: record.backup.appendingPathComponent("nested/database"))
            }
        }
        let plan = try await worker.prepare(request)
        do { _ = try await worker.migrate(plan); XCTFail("Expected verification failure") }
        catch {}
        XCTAssertEqual(try content(request.source), "valuable data")
        let source = request.source
        let next = engine { phase in
            if phase == .copying { try Data("new source data".utf8).write(to: source.appendingPathComponent("nested/database")) }
        }
        let nextPlan = try await next.prepare(request)
        do { _ = try await next.migrate(nextPlan); XCTFail("Expected changed-source failure") }
        catch {}
        XCTAssertEqual(try content(request.source), "new source data")
        XCTAssertEqual(try self.journal.records().first?.phase, .rolledBack)
    }

    func testDisconnectedTargetRollsBackAfterOriginalWasMoved() async throws {
        let volumes = self.volumes!
        let worker = engine { phase in if phase == .verifying { volumes.disconnected = true } }
        let plan = try await worker.prepare(request)
        do { _ = try await worker.migrate(plan); XCTFail("Expected disconnected disk failure") }
        catch {}
        XCTAssertEqual(try content(request.source), "valuable data")
        XCTAssertEqual(try journal.records().first?.phase, .rolledBack)
    }

    func testNoOverwriteWhenApplicationRecreatesSourceDuringRollback() async throws {
        let journal = self.journal!
        let worker = engine { phase in
            if phase == .verifying, let record = try journal.records().first {
                try FileManager.default.removeItem(at: record.source)
                try FileManager.default.createDirectory(at: record.source, withIntermediateDirectories: false)
                try Data("keep me".utf8).write(to: record.source.appendingPathComponent("new-data"))
                throw MigrationFailure("Recreated path")
            }
        }
        let plan = try await worker.prepare(request)
        do { _ = try await worker.migrate(plan); XCTFail("Expected path conflict") }
        catch {}
        let record = try XCTUnwrap(journal.records().first)
        XCTAssertEqual(record.phase, .recoveryRequired)
        XCTAssertEqual(try String(contentsOf: record.source.appendingPathComponent("new-data"), encoding: .utf8), "keep me")
        XCTAssertEqual(try content(record.original), "valuable data")
        do { _ = try await worker.recover(record); XCTFail("Must not overwrite conflict") }
        catch {}
        XCTAssertEqual(try content(record.original), "valuable data")
    }

    func testRestartRecoveryRestoresLocalOriginalEvenWithoutExternalDisk() async throws {
        let record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .switching)
        try FileManager.default.moveItem(at: record.source, to: record.original)
        try FileManager.default.createSymbolicLink(atPath: record.source.path, withDestinationPath: record.destination.path)
        try journal.save(record)
        volumes.disconnected = true
        let recovered = try await engine().recover(record)
        XCTAssertEqual(recovered.phase, .rolledBack)
        XCTAssertEqual(try content(record.source), "valuable data")
    }

    func testDirectoryMapShowsProjectAndOriginalPathWithoutBookmarksAndSkipsRemovedFolders() throws {
        var record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .completed)
        try FileManager.default.createDirectory(at: record.transaction, withIntermediateDirectories: true)
        let removed = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .restored)
        let url = try XCTUnwrap(MigrationDirectoryMap.write(records: [record, removed], target: target))
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("//"))
        XCTAssertFalse(text.contains("bookmark"))
        let json = text.split(separator: "\n").filter { !$0.hasPrefix("//") }.joined(separator: "\n")
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let map = try decoder.decode(MigrationDirectoryMap.Document.self, from: Data(json.utf8))
        let entry = try XCTUnwrap(map.directories[record.id.uuidString])
        XCTAssertEqual(entry.projectName, request.application.name)
        XCTAssertEqual(entry.originalDirectoryName, request.directoryName)
        XCTAssertEqual(entry.originalPath, request.source.path)
        XCTAssertEqual(entry.dataDirectory, record.destination.path)
        XCTAssertNil(map.directories[removed.id.uuidString])
        try journal.save(record)
        record.phase = .restored
        try journal.save(record)
        let updated = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(updated.contains("restored"))
        XCTAssertFalse(updated.contains("completed"))
    }

    func testDirectoryMapRejectsRedirectedOutputWithoutChangingItsTarget() throws {
        let record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .completed)
        try FileManager.default.createDirectory(at: record.transaction, withIntermediateDirectories: true)
        let protected = root.appendingPathComponent("unrelated.json5")
        try Data("keep this".utf8).write(to: protected)
        let output = target.appendingPathComponent("Maco-Migrations/directory-map.json5")
        try FileManager.default.createSymbolicLink(at: output, withDestinationURL: protected)
        XCTAssertThrowsError(try MigrationDirectoryMap.write(records: [record], target: target))
        XCTAssertEqual(try String(contentsOf: protected, encoding: .utf8), "keep this")
        // A failed explanatory map must not prevent the private recovery journal from committing.
        try journal.save(record)
        XCTAssertEqual(try journal.records().first?.id, record.id)
    }

    func testNewMigrationUIRecommendsSevenZipWith512MiBVolumes() {
        let model = StorageMigrationViewModel(engine: engine(), discovery: MigrationBatchFixtureDiscovery(candidates: []))
        XCTAssertEqual(model.transferMethod, .sevenZip)
        XCTAssertEqual(model.archiveVolume, .mib512)
        XCTAssertTrue(MigrationTransferMethod.sevenZip.selectionTitle.contains(L10n.tr("（推荐）")))
    }

    func testExternalSDKRestoreKeepsExternalDataAndUpdatesOnlySDKConfiguration() async throws {
        let home = sourceParent.appendingPathComponent("home")
        let parent = home.appendingPathComponent("Library/Android")
        let external = target.appendingPathComponent("sdk")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: external.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data("current SDK".utf8).write(to: external.appendingPathComponent("nested/database"))
        let shell = "export OUT_DEV='/keep/dev'\nexport ANDROID_HOME=$OUT_DEV/Android/sdk\nexport ADB_HOME=$ANDROID_HOME/platform-tools\nexport PATH=$PATH:$ANDROID_HOME/platform-tools\n"
        try Data(shell.utf8).write(to: home.appendingPathComponent(".zshrc"))
        let worker = MigrationEngine(home: home, volumes: volumes, access: MigrationTestAccess(), journal: journal,
            applications: applications, sourceAllowed: { _ in true }, budgetFactory: { MigrationWorkBudget.testing(cancel: $0.check) })
        let record = try await worker.registerExternalSDK(.init(path: external.path, bookmark: nil), parent: .init(path: parent.path, bookmark: nil),
            target: .init(path: target.path, bookmark: nil), configurationHome: .init(path: home.path, bookmark: nil),
            application: .init(name: "Android SDK", bundleIdentifier: "com.google.android.studio", path: ""))
        XCTAssertEqual(record.phase, .externalRestoreReady)
        do { try await worker.stopExternalSDKADB(record); XCTFail("The isolated test host must not run a real SDK command") }
        catch { XCTAssertEqual(error.localizedDescription, L10n.tr("测试宿主不能控制真实应用。")) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.source.path))
        _ = try await worker.inspectRestore(record)
        let restored = try await worker.restore(record)
        XCTAssertEqual(restored.phase, .restored)
        XCTAssertEqual(try content(restored.source), "current SDK")
        XCTAssertEqual(try content(external), "current SDK")
        XCTAssertFalse((try FileManager.default.attributesOfItem(atPath: restored.source.path)[.type] as? FileAttributeType) == .typeSymbolicLink)
        let updated = try String(contentsOf: home.appendingPathComponent(".zshrc"), encoding: .utf8)
        XCTAssertTrue(updated.contains("export OUT_DEV='/keep/dev'"))
        XCTAssertTrue(updated.contains("export PATH=$PATH:$ANDROID_HOME/platform-tools"))
        XCTAssertTrue(updated.contains("ANDROID_HOME=" + ShellArgument.quote(restored.source.path)))
        XCTAssertEqual(try String(contentsOf: restored.transaction.appendingPathComponent("configuration-backup/.zshrc"), encoding: .utf8), shell)
    }

    func testExternalSDKConfigurationFailureKeepsBothCopiesAndCanResume() async throws {
        let home = sourceParent.appendingPathComponent("home")
        let parent = home.appendingPathComponent("Library/Android")
        let external = target.appendingPathComponent("sdk")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: external.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data("SDK remains safe".utf8).write(to: external.appendingPathComponent("nested/database"))
        let originalConfig = home.appendingPathComponent("original-config")
        try Data("export ANDROID_HOME=/old/sdk\n".utf8).write(to: originalConfig)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".zshrc"), withDestinationURL: originalConfig)
        let worker = MigrationEngine(home: home, volumes: volumes, access: MigrationTestAccess(), journal: journal,
            applications: applications, sourceAllowed: { _ in true }, budgetFactory: { MigrationWorkBudget.testing(cancel: $0.check) })
        let record = try await worker.registerExternalSDK(.init(path: external.path, bookmark: nil), parent: .init(path: parent.path, bookmark: nil),
            target: .init(path: target.path, bookmark: nil), configurationHome: .init(path: home.path, bookmark: nil),
            application: .init(name: "Android SDK", bundleIdentifier: "com.google.android.studio", path: ""))
        do { _ = try await worker.restore(record); XCTFail("Symlinked configuration needs user review") } catch { }
        let interrupted = try XCTUnwrap(try journal.records().first { $0.id == record.id })
        XCTAssertEqual(interrupted.phase, .restoreRecoveryRequired)
        XCTAssertEqual(try content(interrupted.source), "SDK remains safe")
        XCTAssertEqual(try content(external), "SDK remains safe")
        XCTAssertEqual(try String(contentsOf: originalConfig, encoding: .utf8), "export ANDROID_HOME=/old/sdk\n")
        try FileManager.default.removeItem(at: home.appendingPathComponent(".zshrc"))
        try Data("export ANDROID_HOME=/old/sdk\n".utf8).write(to: home.appendingPathComponent(".zshrc"))
        let completed = try await worker.resume(interrupted)
        XCTAssertEqual(completed.phase, .restored)
        XCTAssertEqual(try content(completed.source), "SDK remains safe")
        XCTAssertEqual(try content(external), "SDK remains safe")
    }

    func testExternalSDKRejectsWrongInternalTargetAndExistingDestination() async throws {
        let home = sourceParent.appendingPathComponent("home")
        let parent = home.appendingPathComponent("Library/Android")
        let external = target.appendingPathComponent("sdk")
        try FileManager.default.createDirectory(at: parent.appendingPathComponent("sdk"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        let worker = MigrationEngine(home: home, volumes: volumes, access: MigrationTestAccess(), journal: journal,
            applications: applications, sourceAllowed: { _ in true })
        do {
            _ = try await worker.registerExternalSDK(.init(path: external.path, bookmark: nil), parent: .init(path: parent.path, bookmark: nil),
                target: .init(path: target.path, bookmark: nil), configurationHome: .init(path: home.path, bookmark: nil),
                application: .init(name: "Android SDK", bundleIdentifier: "com.google.android.studio", path: ""))
            XCTFail("An existing SDK must never be overwritten")
        } catch { }
        XCTAssertTrue(try journal.records().isEmpty)
        var record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .externalRestoreReady)
        record.externalSDK = .init(path: external.path, bookmark: nil); record.sdkConfigurationHome = .init(path: home.path, bookmark: nil)
        XCTAssertThrowsError(try record.validateExternalSDK(home: home))
    }

    func testSDKConfigurationQuotesPathsAndPreservesUnrelatedVariables() {
        let destination = URL(fileURLWithPath: "/Users/a'b/$literal/sdk")
        let text = "export ANDROID_HOME=$OLD/sdk\n# ANDROID_HOME=comment\nexport OUT_DEV=keep\nexport PATH=$PATH:$ANDROID_HOME/tools\n"
        let updated = AndroidSDKRestoreConfiguration.rewritten(text, destination: destination)
        XCTAssertTrue(updated.contains("ANDROID_HOME=" + ShellArgument.quote(destination.path)))
        XCTAssertTrue(updated.contains("# ANDROID_HOME=comment"))
        XCTAssertTrue(updated.contains("export OUT_DEV=keep"))
        XCTAssertTrue(updated.contains("export PATH=$PATH:$ANDROID_HOME/tools"))
    }

    func testRecoveryReviewInspectsCurrentDataWithoutChangingDirectoriesOrJournal() async throws {
        let worker = engine()
        let plan = try await worker.prepare(request)
        let record = try await worker.migrate(plan)
        try Data("latest external edits".utf8).write(to: record.destination.appendingPathComponent("nested/database"))
        let check = try await worker.inspectRestore(record)
        XCTAssertGreaterThan(check.bytes, plan.bytes)
        XCTAssertGreaterThanOrEqual(check.requiredBytes, check.bytes)
        XCTAssertEqual(try journal.records().first { $0.id == record.id }?.phase, .completed)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: record.source.path), record.destination.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.restoreStaging.path))
        XCTAssertEqual(try content(record.destination), "latest external edits")
        XCTAssertEqual(try content(record.backup), "valuable data")
    }

    func testWebRestoreReviewDoesNotQuitApplicationsBeforeConfirmation() async throws {
        let worker = engine()
        let record = try await worker.migrate(worker.prepare(request))
        let before = applications.quitCount
        applications.refusesQuit = true
        _ = try await worker.inspectRestore(record, stopApplications: false)
        XCTAssertEqual(applications.quitCount, before)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: record.source.path), record.destination.path)
        do { _ = try await worker.restore(record); XCTFail("Confirmed restore must still enforce application shutdown") }
        catch { XCTAssertEqual(applications.quitCount, before + 1) }
    }

    func testRecoveryReviewRejectsInsufficientInternalSpaceAndReplacedLink() async throws {
        let worker = engine()
        let plan = try await worker.prepare(request)
        let record = try await worker.migrate(plan)
        volumes.available = 0
        do { _ = try await worker.inspectRestore(record); XCTFail("Insufficient internal space must block review") }
        catch { XCTAssertTrue(error.localizedDescription.contains(L10n.tr("内置磁盘空间不足，无法恢复当前数据。"))) }
        volumes.available = 1_000_000_000
        try FileManager.default.removeItem(at: record.source)
        try FileManager.default.createDirectory(at: record.source, withIntermediateDirectories: true)
        do { _ = try await worker.inspectRestore(record); XCTFail("A replaced original path must block recovery") }
        catch { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.restoreStaging.path))
        XCTAssertEqual(try content(record.destination), "valuable data")
    }

    func testRestoreUsesLatestExternalDataAndRetainsBothExternalCopies() async throws {
        let worker = engine()
        let plan = try await worker.prepare(request)
        let record = try await worker.migrate(plan)
        try Data("edited after migration".utf8).write(to: record.destination.appendingPathComponent("nested/database"))
        let restored = try await worker.restore(record)
        XCTAssertEqual(restored.phase, .restored)
        XCTAssertEqual(try content(restored.source), "edited after migration")
        XCTAssertEqual(try content(restored.backup), "valuable data")
        XCTAssertEqual(try content(restored.destination), "edited after migration")
    }

    func testInsufficientSpaceAndDifferentDiskIdentityNeverSwitchSource() async throws {
        let worker = engine()
        volumes.available = 1
        do { _ = try await worker.prepare(request); XCTFail("Expected insufficient space") }
        catch {}
        volumes.available = 1_000_000_000
        let plan = try await worker.prepare(request)
        volumes.externalID = "replacement-disk"
        do { _ = try await worker.migrate(plan); XCTFail("Expected disk identity rejection") }
        catch {}
        XCTAssertEqual(try content(request.source), "valuable data")
        XCTAssertTrue(try journal.records().isEmpty)
    }

    func testCancellationAndQuitRefusalDoNotModifySource() async throws {
        let worker = engine()
        let plan = try await worker.prepare(request)
        let cancellation = MigrationCancellation(); cancellation.cancel()
        do { _ = try await worker.migrate(plan, cancellation: cancellation); XCTFail("Expected cancellation") }
        catch {}
        XCTAssertEqual(applications.quitCount, 0)
        applications.refusesQuit = true
        do { _ = try await worker.migrate(plan); XCTFail("Expected quit rejection") }
        catch {}
        XCTAssertEqual(try content(request.source), "valuable data")
    }

    func testRunningApplicationAndUnsafeLinksAreRejected() async throws {
        applications.remainsRunning = true
        let worker = engine()
        let plan = try await worker.prepare(request)
        do { _ = try await worker.migrate(plan); XCTFail("Expected application running") }
        catch {}
        XCTAssertEqual(try content(request.source), "valuable data")
        try FileManager.default.createSymbolicLink(atPath: request.source.appendingPathComponent("escape").path, withDestinationPath: target.path)
        applications.remainsRunning = false
        let unsafePlan = try await worker.prepare(request)
        do { _ = try await worker.migrate(unsafePlan); XCTFail("Expected escaping symlink rejection after quit") }
        catch {}
        XCTAssertEqual(try content(request.source), "valuable data")
    }

    func testPreflightDoesNotBlockTemporaryRuntimeFilesBeforeApplicationQuit() async throws {
        let fifo = request.source.appendingPathComponent("runtime-pipe")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        let worker = engine()
        let plan = try await worker.prepare(request)
        do { _ = try await worker.migrate(plan); XCTFail("Remaining special files must be rejected after quit") }
        catch {}
        XCTAssertEqual(applications.quitCount, 1)
        XCTAssertEqual(try content(request.source), "valuable data")
    }

    func testUnsafeSourceAndNestedDestinationAreRejectedWithoutChanges() async throws {
        XCTAssertFalse(MigrationEngine.defaultSourceAllowed(URL(fileURLWithPath: "/Applications")))
        XCTAssertFalse(MigrationEngine.defaultSourceAllowed(URL(fileURLWithPath: "/System/Library")))
        let worker = engine()
        let unsafe = MigrationRequest(application: request.application, sourceParent: request.sourceParent, directoryName: "../internal", targetRoot: request.targetRoot)
        do { _ = try await worker.prepare(unsafe); XCTFail("Expected traversal rejection") }
        catch {}
        let nested = MigrationRequest(application: request.application, sourceParent: request.sourceParent, directoryName: request.directoryName,
                                      targetRoot: .init(path: request.source.appendingPathComponent("nested").path, bookmark: nil))
        do { _ = try await worker.prepare(nested); XCTFail("Expected nested path rejection") }
        catch {}
        XCTAssertEqual(try content(request.source), "valuable data")
    }

    func testStaleHistoryCannotRollBackACompletedMigration() async throws {
        let worker = engine()
        let plan = try await worker.prepare(request)
        var stale = try await worker.migrate(plan)
        stale.phase = .switching
        do { _ = try await worker.recover(stale); XCTFail("Must load the current journal state") }
        catch {}
        XCTAssertEqual(try journal.records().first?.phase, .completed)
        XCTAssertEqual(try content(request.source), "valuable data")
    }

    func testInterruptedRestoreRetainsExternalLinkAndCanRecoverItsJournal() async throws {
        let worker = engine()
        let plan = try await worker.prepare(request)
        let completed = try await worker.migrate(plan)
        let failing = engine { phase in if phase == .restoring { throw MigrationFailure("Injected restore failure") } }
        do { _ = try await failing.restore(completed); XCTFail("Expected interrupted restore") }
        catch {}
        let record = try XCTUnwrap(journal.records().first)
        XCTAssertEqual(record.phase, .restoring)
        XCTAssertEqual(try content(record.source), "valuable data")
        let recovered = try await worker.recover(record)
        XCTAssertEqual(recovered.phase, .completed)
        XCTAssertEqual(try content(record.destination), "valuable data")
    }

    func testDockerBackupPreservesOriginalAndRequiresOfficialHandoff() async throws {
        applications.allowProfiles = true
        let docker = MigrationRequest(application: .init(name: "Docker", bundleIdentifier: "com.docker.docker", path: request.application.path),
                                      sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.targetRoot, profile: .dockerDesktop)
        try Data(repeating: 7, count: 4096).write(to: docker.source.appendingPathComponent("Docker.raw"))
        let original = try MigrationManifest.read(docker.source)
        let worker = engine()
        let plan = try await worker.prepare(docker)
        do { _ = try await worker.migrate(plan); XCTFail("Docker must never use the symlink migration path") }
        catch {}
        let record = try await worker.backupDocker(plan)
        XCTAssertEqual(record.phase, .vendorBackupReady)
        XCTAssertTrue(record.phase.isFinished)
        XCTAssertFalse(record.originalRemoved)
        XCTAssertEqual(try MigrationManifest.read(docker.source), original)
        XCTAssertEqual(try MigrationManifest.read(record.backup), original)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: record.destination.path).isEmpty)
        do { _ = try await worker.restore(record); XCTFail("Vendor backup is not a completed migration") }
        catch {}
    }

    func testProfileCannotBeUsedWithAnotherApplicationIdentifier() async throws {
        applications.allowProfiles = true
        let invalid = MigrationRequest(application: request.application, sourceParent: request.sourceParent,
                                       directoryName: request.directoryName, targetRoot: request.targetRoot, profile: .xcodeArchives)
        do { _ = try await engine().prepare(invalid); XCTFail("Expected profile identity mismatch") }
        catch {}
        XCTAssertEqual(try content(request.source), "valuable data")
    }

    func testMissingBookmarkAndCorruptJournalFailClosed() async throws {
        XCTAssertThrowsError(try SecurityScopedMigrationAccess().access(request.sourceParent))
        let badDirectory = root.appendingPathComponent("corrupt-journal")
        try FileManager.default.createDirectory(at: badDirectory, withIntermediateDirectories: true)
        try Data("invalid".utf8).write(to: badDirectory.appendingPathComponent("bad.json"))
        XCTAssertThrowsError(try MigrationJournal(directory: badDirectory).records())
    }

    func testDeveloperProfilesPreserveExecutableLinksAndRestoreLatestData() async throws {
        applications.allowProfiles = true
        let executable = request.source.appendingPathComponent("nested/node")
        try Data("fixture executable".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try FileManager.default.createSymbolicLink(atPath: request.source.appendingPathComponent("node").path, withDestinationPath: "nested/node")
        for profile: MigrationProfile in [.npmCache, .nvmCache, .nvmVersions, .vscodeExtensions, .vscodeData, .androidData, .androidUserData, .userCache, .developerData] {
            let app = MigrationApplication(name: profile.titleKey, bundleIdentifier: profile.bundleIdentifier!, path: profile.isCommandLineTool ? "" : request.application.path)
            let selected = MigrationRequest(application: app, sourceParent: request.sourceParent, directoryName: request.directoryName,
                                            targetRoot: request.targetRoot, profile: profile)
            let before = try MigrationManifest.read(selected.source)
            let worker = engine()
            let plan = try await worker.prepare(selected)
            let record = try await worker.migrate(plan)
            XCTAssertEqual(record.phase, .completed)
            XCTAssertEqual(try MigrationManifest.read(record.destination), before)
            XCTAssertEqual(try MigrationManifest.read(record.backup), before)
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: record.destination.appendingPathComponent("node").path), "nested/node")
            try Data(profile.rawValue.utf8).write(to: record.destination.appendingPathComponent("nested/database"))
            let restored = try await worker.restore(record)
            XCTAssertEqual(restored.phase, .restored)
            XCTAssertEqual(try content(restored.source), profile.rawValue)
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: executable.path)[.posixPermissions] as? Int, 0o755)
        }
    }

    func testHuggingFaceSnapshotsRemainReadableThroughOriginalPathsAndRestoreLatestData() async throws {
        applications.allowProfiles = true
        let selected = MigrationRequest(application: .init(name: "Hugging Face", bundleIdentifier: MigrationProfile.huggingFaceCache.bundleIdentifier!, path: ""), sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.targetRoot, profile: .huggingFaceCache)
        let repo = selected.source.appendingPathComponent("hub/models--fixture--model")
        for directory in ["blobs", "snapshots/revision", "refs"] {
            try FileManager.default.createDirectory(at: repo.appendingPathComponent(directory), withIntermediateDirectories: true)
        }
        let blob = repo.appendingPathComponent("blobs/hash")
        try Data("model weights fixture".utf8).write(to: blob)
        let snapshot = repo.appendingPathComponent("snapshots/revision/model.safetensors")
        try FileManager.default.createSymbolicLink(atPath: snapshot.path, withDestinationPath: "../../blobs/hash")
        try Data("revision".utf8).write(to: repo.appendingPathComponent("refs/main"))
        for path in ["datasets/state", "xet/chunk-cache", "hub/.locks/download.lock", "hub/blobs/partial.incomplete"] {
            let file = selected.source.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("cache fixture".utf8).write(to: file)
        }
        // Simulate an AI tool's existing model reference pointing into the original cache.
        let consumer = root.appendingPathComponent("consumer-model.safetensors")
        try FileManager.default.createSymbolicLink(at: consumer, withDestinationURL: snapshot)
        let worker = engine()
        let plan = try await worker.prepare(selected)
        let record = try await worker.migrate(plan)
        XCTAssertEqual(record.phase, .completed)
        XCTAssertFalse(record.originalRemoved)
        XCTAssertEqual(record.awaitingApplicationValidation, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.original.path))
        XCTAssertEqual(try String(contentsOf: consumer, encoding: .utf8), "model weights fixture")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: snapshot.path), "../../blobs/hash")
        try Data("updated weights".utf8).write(to: blob)
        XCTAssertEqual(try String(contentsOf: consumer, encoding: .utf8), "updated weights")
        XCTAssertEqual(try String(contentsOf: record.backup.appendingPathComponent("hub/models--fixture--model/blobs/hash"), encoding: .utf8), "model weights fixture")
        let cleaned = try await worker.confirmApplicationValidation(record)
        XCTAssertTrue(cleaned.originalRemoved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.original.path))
        XCTAssertEqual(try String(contentsOf: consumer, encoding: .utf8), "updated weights")
        let restored = try await worker.restore(cleaned)
        XCTAssertEqual(restored.phase, .restored)
        XCTAssertEqual(try String(contentsOf: consumer, encoding: .utf8), "updated weights")
    }

    func testNodeVersionsSwitchFailureRollsBackExecutableDirectory() async throws {
        applications.allowProfiles = true
        let selected = MigrationRequest(application: .init(name: "nvm", bundleIdentifier: "io.nvm", path: ""),
                                        sourceParent: request.sourceParent, directoryName: request.directoryName,
                                        targetRoot: request.targetRoot, profile: .nvmVersions)
        let worker = engine { phase in if phase == .verifying { throw MigrationFailure("Fixture switch failure") } }
        let before = try MigrationManifest.read(selected.source)
        let plan = try await worker.prepare(selected)
        do { _ = try await worker.migrate(plan); XCTFail("Expected rollback") }
        catch {}
        XCTAssertEqual(try journal.records().first?.phase, .rolledBack)
        XCTAssertEqual(try MigrationManifest.read(selected.source), before)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: selected.source.path)[.type] as? FileAttributeType, .typeDirectory)
    }

    func testAppleCleanupPreparesApplicationsAndPreservesOriginalWhenNormalQuitFails() async throws {
        applications.allowProfiles = true
        let apple = MigrationRequest(application: .init(name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", path: request.application.path),
            sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.targetRoot, profile: .developerData)
        let worker = engine()
        let record = try await worker.migrate(worker.prepare(apple))
        let before = applications.quitCount
        applications.refusesQuit = true
        do { _ = try await worker.confirmApplicationValidation(record); XCTFail("Must stop when normal quit is refused") }
        catch { XCTAssertEqual(error.localizedDescription, "Fixture application refused quit") }
        XCTAssertEqual(applications.quitCount, before + 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.original.path))
        XCTAssertEqual(try content(record.original), "valuable data")
        applications.refusesQuit = false
        let cleaned = try await worker.confirmApplicationValidation(record)
        XCTAssertTrue(cleaned.originalRemoved)
        XCTAssertEqual(applications.quitCount, before + 2)
    }

    func testApplicationValidationCleanupRejectsDamagedBackupAndKeepsOriginal() async throws {
        applications.allowProfiles = true
        let selected = MigrationRequest(application: .init(name: "HF", bundleIdentifier: MigrationProfile.huggingFaceCache.bundleIdentifier!, path: ""), sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.targetRoot, profile: .huggingFaceCache)
        let worker = engine()
        let plan = try await worker.prepare(selected)
        let record = try await worker.migrate(plan)
        try Data("damaged backup".utf8).write(to: record.backup.appendingPathComponent("nested/database"))
        do { _ = try await worker.confirmApplicationValidation(record); XCTFail("Must retain original") } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.original.path))
        XCTAssertEqual(try content(record.original), "valuable data")
    }

    func testArchiveRestoresExistingQuarantineExactlyWithoutRemovingNewAttributes() throws {
        XCTAssertFalse(MigrationManifest.isComparableExtendedAttribute("com.apple.provenance"))
        for name in ["com.apple.quarantine", "com.apple.macl", "com.apple.ResourceFork", "com.apple.provenance.custom", "com.maco.archive-test"] {
            XCTAssertTrue(MigrationManifest.isComparableExtendedAttribute(name))
        }
        let file = request.source.appendingPathComponent("nested/database")
        let tag = Array("0081;00000000;Fixture;".utf8)
        XCTAssertEqual(tag.withUnsafeBytes { setxattr(file.path, "com.apple.quarantine", $0.baseAddress, tag.count, 0, 0) }, 0)
        let expected = try MigrationManifest.read(request.source)
        let destination = target.appendingPathComponent("metadata-fixture")
        let budget = MigrationWorkBudget.testing()
        try MigrationFileCopier.copy(request.source, to: destination, manifest: expected, budget: budget, progress: { _, _ in }, check: {})
        let changed = Array("0083;00000000;Tar;".utf8)
        XCTAssertEqual(changed.withUnsafeBytes { setxattr(destination.appendingPathComponent("nested/database").path, "com.apple.quarantine", $0.baseAddress, changed.count, 0, 0) }, 0)
        try MigrationArchiveTransfer.preserveSourceQuarantine(request.source, destination: destination, budget: budget, check: {})
        try expected.verify(destination, budget: budget, progress: { _, _ in }, check: {})
        XCTAssertEqual(changed.withUnsafeBytes { setxattr(destination.appendingPathComponent("empty").path, "com.apple.quarantine", $0.baseAddress, changed.count, 0, 0) }, 0)
        try MigrationArchiveTransfer.preserveSourceQuarantine(request.source, destination: destination, budget: budget, check: {})
        XCTAssertThrowsError(try expected.verify(destination, budget: budget, progress: { _, _ in }, check: {}))
    }

    func testRestoredPendingValidationCannotBeCleanedUsingStaleRecord() async throws {
        applications.allowProfiles = true
        let selected = MigrationRequest(application: .init(name: "HF", bundleIdentifier: MigrationProfile.huggingFaceCache.bundleIdentifier!, path: ""), sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.targetRoot, profile: .huggingFaceCache)
        let worker = engine()
        let plan = try await worker.prepare(selected)
        let record = try await worker.migrate(plan)
        _ = try await worker.restore(record)
        do { _ = try await worker.confirmApplicationValidation(record); XCTFail("Must reject stale record") } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.original.path))
        XCTAssertEqual(try content(record.source), "valuable data")
    }

    func testNvmPreservesHostToolAndGlobalPackageLinksWithoutFollowingTargets() async throws {
        applications.allowProfiles = true
        let outside = root.appendingPathComponent("host-python")
        try Data("host tool must stay outside the migration".utf8).write(to: outside)
        let links = ["python": outside.path, "broken-npm-link": "missing-project", "absolute-bin": request.source.appendingPathComponent("nested/database").path]
        for (name, target) in links { try FileManager.default.createSymbolicLink(atPath: request.source.appendingPathComponent(name).path, withDestinationPath: target) }
        XCTAssertThrowsError(try MigrationManifest.read(request.source))
        for profile: MigrationProfile in [.nvmCache, .nvmVersions] {
            let selected = MigrationRequest(application: .init(name: "nvm", bundleIdentifier: "io.nvm", path: ""),
                                            sourceParent: request.sourceParent, directoryName: request.directoryName,
                                            targetRoot: request.targetRoot, profile: profile)
            let before = try MigrationManifest.read(selected.source, preserveSymbolicLinks: true)
            let worker = engine()
            let plan = try await worker.prepare(selected)
            let record = try await worker.migrate(plan)
            XCTAssertEqual(record.phase, .completed)
            XCTAssertEqual(try MigrationManifest.read(record.destination, preserveSymbolicLinks: true), before)
            for (name, target) in links {
                XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: record.destination.appendingPathComponent(name).path), target)
            }
            XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "host tool must stay outside the migration")
            let restored = try await worker.restore(record)
            XCTAssertEqual(restored.phase, .restored)
            XCTAssertEqual(try MigrationManifest.read(selected.source, preserveSymbolicLinks: true), before)
        }
    }

    func testXcodeDerivedDataPreservesExternalCachesForBothTransfersAndRestore() async throws {
        applications.allowProfiles = true
        let outside = root.appendingPathComponent("external-project-cache")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let payload = outside.appendingPathComponent("module.pcm")
        try Data("external cache stays outside transaction".utf8).write(to: payload)
        let links = ["ModuleCache.noindex": outside.path,
                     "ProjectDerivedData": "../../external-project-cache",
                     "missing-build-cache": root.appendingPathComponent("missing-cache").path,
                     "absolute-internal": request.source.appendingPathComponent("nested/database").path]
        for (name, target) in links {
            try FileManager.default.createSymbolicLink(atPath: request.source.appendingPathComponent(name).path, withDestinationPath: target)
        }
        XCTAssertThrowsError(try MigrationManifest.read(request.source))
        XCTAssertFalse(MigrationProfile.generic.preservesToolLinks)
        XCTAssertFalse(MigrationProfile.xcodeArchives.preservesToolLinks)
        XCTAssertFalse(MigrationProfile.xcodeDeviceSupport.preservesToolLinks)
        for method: MigrationTransferMethod in [.direct, .sevenZip] {
            let selected = MigrationRequest(application: .init(name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", path: "/fixture/Xcode.app"),
                sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.targetRoot,
                profile: .xcodeDerivedData, transferMethod: method)
            let before = try MigrationManifest.read(selected.source, preserveSymbolicLinks: true)
            let worker = engine()
            let plan = try await worker.prepare(selected)
            let record = try await worker.migrate(plan)
            XCTAssertEqual(record.phase, .completed)
            XCTAssertFalse(record.originalRemoved)
            XCTAssertEqual(record.awaitingApplicationValidation, true)
            for copy in [record.backup, record.destination] {
                XCTAssertEqual(try MigrationManifest.read(copy, preserveSymbolicLinks: true), before)
                for (name, target) in links {
                    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: copy.appendingPathComponent(name).path), target)
                }
                XCTAssertNil(try before.entry("ModuleCache.noindex/module.pcm"))
            }
            XCTAssertEqual(try Data(contentsOf: record.source.appendingPathComponent("ModuleCache.noindex/module.pcm")), try Data(contentsOf: payload))
            _ = try await worker.restore(record)
            XCTAssertEqual(try MigrationManifest.read(selected.source, preserveSymbolicLinks: true), before)
            XCTAssertEqual(try String(contentsOf: payload), "external cache stays outside transaction")
        }
    }
    func testArchiveLayoutIsSeparateAndLegacyRecordsKeepTheirOriginalLocation() throws {
        let record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .preparing)
        XCTAssertEqual(record.archiveBase.deletingLastPathComponent(), record.transaction.appendingPathComponent("archives", isDirectory: true))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        json.removeValue(forKey: "archiveLayoutVersion")
        let legacy = try JSONDecoder().decode(MigrationRecord.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(legacy.archiveLayoutVersion)
        XCTAssertEqual(legacy.archiveBase.path, legacy.transaction.appendingPathComponent("transfer.7z").path)
    }
    func testFailedArchiveCleanupKeepsBackupsDataUnknownFilesAndPausedWork() throws {
        var record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .backingUp)
        try FileManager.default.createDirectory(at: record.archiveDirectory, withIntermediateDirectories: true)
        for directory in [record.backup, record.destination] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let part = record.archiveDirectory.appendingPathComponent("transfer.7z.001")
        try Data("incomplete compressed fixture".utf8).write(to: part)
        XCTAssertThrowsError(try MigrationArchiveTransfer.cleanupFailed(record))
        XCTAssertTrue(FileManager.default.fileExists(atPath: part.path))
        record.phase = .rolledBack
        let unknown = record.archiveDirectory.appendingPathComponent("user-note.txt")
        try Data("keep".utf8).write(to: unknown)
        XCTAssertEqual(try MigrationArchiveTransfer.cleanupFailed(record), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unknown.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.backup.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.destination.path))
        try FileManager.default.createSymbolicLink(atPath: part.path, withDestinationPath: request.source.path)
        XCTAssertThrowsError(try MigrationArchiveTransfer.cleanupFailed(record))
        XCTAssertEqual(try content(request.source), "valuable data")
    }
    func testSevenZipFailureAutomaticallyRemovesOnlyItsArchivesAfterRollback() async throws {
        let selected = MigrationRequest(application: request.application, sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.targetRoot, transferMethod: .sevenZip)
        let worker = engine { if $0 == .copying { throw MigrationFailure("fixture failure after backup") } }
        let plan = try await worker.prepare(selected)
        do { _ = try await worker.migrate(plan); XCTFail("Expected failure") } catch {}
        let record = try XCTUnwrap(journal.records().first)
        XCTAssertEqual(record.phase, .rolledBack)
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.archiveDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.backup.path))
        XCTAssertEqual(try content(request.source), "valuable data")
    }

    func testSevenZipPreservesPhysicalAppleDoubleFilesNestedNamesAndMacMetadata() async throws {
        let payload = Data([0, 5, 22, 7, 0, 2, 0, 0] + Array(repeating: 0, count: 16) + [0, 1, 0, 0, 0, 2, 0, 0, 0, 38, 0, 0, 0, 4, 77, 97, 99, 111])
        let ordinary = request.source.appendingPathComponent("LICENSE")
        try Data("license fixture".utf8).write(to: ordinary)
        try payload.write(to: request.source.appendingPathComponent("._LICENSE"))
        try Data("prefix collision must stay unchanged".utf8).write(to: request.source.appendingPathComponent("A0LICENSE"))
        let nested = request.source.appendingPathComponent("._folder")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("nested".utf8).write(to: nested.appendingPathComponent("LICENSE"))
        try payload.write(to: nested.appendingPathComponent("._LICENSE"))
        try FileManager.default.createSymbolicLink(atPath: request.source.appendingPathComponent("link-to-sidecar").path, withDestinationPath: "._LICENSE")
        let resource = Array("actual resource fork".utf8)
        XCTAssertEqual(resource.withUnsafeBytes { setxattr(ordinary.path, "com.apple.ResourceFork", $0.baseAddress, resource.count, 0, 0) }, 0)
        let attribute = Array("metadata fixture".utf8)
        XCTAssertEqual(attribute.withUnsafeBytes { setxattr(ordinary.path, "com.maco.archive-test", $0.baseAddress, attribute.count, 0, 0) }, 0)
        let chmod = Process(); chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
        chmod.arguments = ["+a", "everyone allow read", ordinary.path]
        try chmod.run(); chmod.waitUntilExit(); XCTAssertEqual(chmod.terminationStatus, 0)
        func acl(_ url: URL) throws -> String {
            guard let value = acl_get_file(url.path, ACL_TYPE_EXTENDED) else { throw POSIXError(.EIO) }
            defer { acl_free(UnsafeMutableRawPointer(value)) }
            guard let text = acl_to_text(value, nil) else { throw POSIXError(.EIO) }
            defer { acl_free(text) }
            return String(cString: text)
        }
        let expectedACL = try acl(ordinary)
        let baseline = try MigrationManifest.read(request.source)
        let selected = MigrationRequest(application: request.application, sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.targetRoot, transferMethod: .sevenZip)
        let worker = engine(); let plan = try await worker.prepare(selected)
        let result = try await worker.migrate(plan)
        XCTAssertTrue(result.originalRemoved)
        XCTAssertEqual(try MigrationManifest.read(result.destination), baseline)
        XCTAssertEqual(try Data(contentsOf: result.destination.appendingPathComponent("._LICENSE")), payload)
        XCTAssertEqual(try acl(result.destination.appendingPathComponent("LICENSE")), expectedACL)
        _ = try await worker.restore(result)
        XCTAssertEqual(try MigrationManifest.read(request.source), baseline)
    }

    func testMissingManifestEntriesReportTheirPathsWithoutWeakeningVerification() throws {
        let before = try MigrationManifest.read(request.source)
        try FileManager.default.removeItem(at: request.source.appendingPathComponent("nested/database"))
        XCTAssertThrowsError(try before.verify(request.source, budget: .testing(), progress: { _, _ in }, check: {})) { error in
            XCTAssertTrue(error.localizedDescription.contains("nested/database"))
        }
    }

    func testSevenZipMigrationPreservesMetadataAndRestoresCurrentData() async throws {
        let file = request.source.appendingPathComponent("nested/database")
        let data = Array("Mac metadata".utf8)
        XCTAssertEqual(data.withUnsafeBytes { setxattr(file.path, "com.maco.archive-test", $0.baseAddress, data.count, 0, 0) }, 0)
        try FileManager.default.createSymbolicLink(atPath: request.source.appendingPathComponent("relative-link").path, withDestinationPath: "nested/database")
        try Data("Finder metadata".utf8).write(to: request.source.appendingPathComponent(".DS_Store"))
        let selected = MigrationRequest(application: request.application, sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.targetRoot, transferMethod: .sevenZip)
        let worker = engine()
        let plan = try await worker.prepare(selected)
        XCTAssertEqual(plan.ignoredMetadataCount, 1)
        var snapshots: [MigrationWorkProgress] = []
        let result = try await worker.migrate(plan) { if let value = $0.workProgress { snapshots.append(value) } }
        XCTAssertEqual(result.phase, .completed)
        XCTAssertTrue(result.originalRemoved)
        XCTAssertGreaterThan(try MigrationArchiveTransfer.volumes(result).count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.destination.appendingPathComponent(".DS_Store").path))
        XCTAssertTrue(snapshots.contains { $0.stage == "正在创建 7z 分包" })
        XCTAssertEqual(snapshots.last?.overallFraction, 1)
        try Data("latest after archive migration".utf8).write(to: result.destination.appendingPathComponent("nested/database"))
        let restored = try await worker.restore(result)
        XCTAssertEqual(try content(restored.source), "latest after archive migration")
    }

    func testSevenZipVolumesRoundTripNvmLinksAndRejectMissingParts() throws {
        guard let tool = MigrationArchiveTransfer.tool else { return XCTFail("Bundled 7z missing") }
        try FileManager.default.createSymbolicLink(atPath: request.source.appendingPathComponent("absolute-tool").path, withDestinationPath: "/opt/homebrew/bin/fixture-not-followed")
        try FileManager.default.createSymbolicLink(atPath: request.source.appendingPathComponent("broken-link").path, withDestinationPath: "missing")
        var data = Data(count: 4 * 1024 * 1024)
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
        try data.write(to: request.source.appendingPathComponent("random"))
        let selected = MigrationRequest(application: .init(name: "nvm", bundleIdentifier: "io.nvm", path: ""), sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.targetRoot, profile: .nvmVersions, transferMethod: .sevenZip)
        let record = MigrationRecord(id: UUID(), request: selected, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .backingUp)
        try FileManager.default.createDirectory(at: record.transaction, withIntermediateDirectories: true)
        let before = try MigrationManifest.read(selected.source, preserveSymbolicLinks: true)
        let budget = MigrationWorkBudget.testing()
        var finalPack: MigrationTransferActivity?
        let activityLock = NSLock()
        _ = try MigrationArchiveTransfer.pack(selected.source, record: record, manifest: before, budget: budget, tool: tool, volumeBytes: 64 * 1024, activity: { value in
            activityLock.lock(); finalPack = value; activityLock.unlock()
        }, progress: { _, _ in }, check: {})
        let parts = try MigrationArchiveTransfer.volumes(record)
        XCTAssertGreaterThan(parts.count, 1)
        XCTAssertEqual(finalPack?.name, parts.last?.lastPathComponent)
        XCTAssertEqual(finalPack?.partCount, parts.count)
        XCTAssertEqual(finalPack?.finished, true)
        var finalRead: MigrationTransferActivity?
        var observedRead = false
        var limits = MigrationResourceLimits.balanced
        limits.bytesPerSecond = 2 * 1024 * 1024
        let readBudget = MigrationWorkBudget(limits: limits, sample: { .init(cpuSeconds: 0, memoryBytes: 0, underPressure: false, critical: false) }, cancel: {})
        try MigrationArchiveTransfer.extract(record, to: record.backup, budget: readBudget, activity: { value in
            activityLock.lock(); defer { activityLock.unlock() }
            finalRead = value
            if value.finished != true, let index = value.partIndex, (1...parts.count).contains(index), value.name == parts[index - 1].lastPathComponent {
                observedRead = true
            }
        }, progress: { _, _ in }, check: {})
        XCTAssertTrue(observedRead, "Real 7z must report an actually open compressed part, not an inferred tar-byte index")
        XCTAssertEqual(finalRead?.partCount, parts.count)
        XCTAssertEqual(finalRead?.finished, true)
        XCTAssertEqual(try MigrationManifest.read(record.backup, preserveSymbolicLinks: true), before)
        try FileManager.default.removeItem(at: parts[1])
        XCTAssertThrowsError(try MigrationArchiveTransfer.extract(record, to: record.destination, budget: budget, progress: { _, _ in }, check: {}))
        XCTAssertEqual(try MigrationManifest.read(selected.source, preserveSymbolicLinks: true), before)
    }

    func testOnlyAppleFormatsAreAcceptedAndRecheckedBeforeMigration() async throws {
        let worker = engine()
        for format in ["exfat", "ntfs", "msdos", "unknown"] {
            volumes.externalFormat = format
            do { _ = try await worker.prepare(request); XCTFail("Unsupported format: " + format) }
            catch {}
            XCTAssertTrue(try journal.records().isEmpty)
            XCTAssertEqual(try content(request.source), "valuable data")
        }
        volumes.externalFormat = "hfs"
        _ = try await worker.prepare(request)
        volumes.externalFormat = "apfs"
        let plan = try await worker.prepare(request)
        volumes.externalFormat = "exfat"
        do { _ = try await worker.migrate(plan); XCTFail("Format must be rechecked") }
        catch {}
        XCTAssertTrue(try journal.records().isEmpty)
    }

    func testArchiveCancellationKeepsSourceAndStopsItsOwnWorkers() throws {
        try Data(repeating: 19, count: 2 * 1024 * 1024).write(to: request.source.appendingPathComponent("large-file"))
        let before = try MigrationManifest.read(request.source)
        let selected = MigrationRequest(application: request.application, sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.targetRoot, transferMethod: .sevenZip)
        let record = MigrationRecord(id: UUID(), request: selected, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .backingUp)
        try FileManager.default.createDirectory(at: record.transaction, withIntermediateDirectories: true)
        let cancellation = MigrationCancellation()
        XCTAssertThrowsError(try MigrationArchiveTransfer.pack(selected.source, record: record, manifest: before, budget: .testing(cancel: cancellation.check), progress: { bytes, _ in
            if bytes > 0 { cancellation.cancel() }
        }, check: cancellation.check))
        XCTAssertEqual(try MigrationManifest.read(request.source), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.destination.path))
    }

    func testCleanupHandlesReadOnlyDirectoriesAfterVerifiedCopy() async throws {
        let nested = request.source.appendingPathComponent("nested")
        var completed: MigrationRecord?
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nested.path)
            if let completed {
                for path in [completed.backup, completed.destination] {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.appendingPathComponent("nested").path)
                }
            }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: nested.path)
        let worker = engine()
        let plan = try await worker.prepare(request)
        let record = try await worker.migrate(plan)
        completed = record
        XCTAssertTrue(record.originalRemoved)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: record.destination.appendingPathComponent("nested").path)[.posixPermissions] as? Int, 0o555)
    }

}

private struct MigrationTestAccess: MigrationAccessProviding {
    func access(_ location: MigrationLocation) throws -> () -> Void { {} }
}
private final class MigrationTestVolumes: MigrationVolumeProviding {
    let internalRoot: URL
    var available: Int64 = 1_000_000_000
    var disconnected = false
    var externalID = "external"
    var externalFormat = "apfs"
    init(internalRoot: URL) { self.internalRoot = internalRoot }
    func volume(at url: URL) throws -> MigrationVolume {
        let internalDisk = url.path.hasPrefix(internalRoot.path)
        if !internalDisk && disconnected { throw MigrationFailure("Disconnected fixture disk") }
        return .init(id: internalDisk ? "internal" : externalID, isInternal: internalDisk, isLocal: true,
                     isReadOnly: false, supportsLinks: true, available: available, fileSystem: internalDisk ? "apfs" : externalFormat)
    }
}
@MainActor
private final class MigrationTestApplications: MigrationApplicationControlling {
    var validationCount = 0
    var quitCount = 0
    var cachePreparationCount = 0
    var allowProfiles = false
    func validateSource(_ request: MigrationRequest) async throws {
        validationCount += 1
        guard request.profile == .generic || allowProfiles else { throw MigrationFailure("Unexpected profile") }
    }
    var refusesQuit = false
    var remainsRunning = false
    func quit(_ application: MigrationApplication) async throws {
        quitCount += 1
        if refusesQuit { throw MigrationFailure("Fixture application refused quit") }
    }
    func prepareForCacheCleanup(_ request: MigrationRequest) async throws {
        cachePreparationCount += 1
        try await prepareForMigration(request)
        try await ensureQuiescent(request)
    }
    func isRunning(_ application: MigrationApplication) -> Bool { remainsRunning }
}

@MainActor
private struct MigrationBatchFixtureDiscovery: MigrationDiscovering {
    let candidates: [MigrationCandidate]
    func scan() async throws -> [MigrationCandidate] { candidates }
}


extension StorageMigrationTests {
    func testArchiveMonitorReadsActualChildDescriptorAndCreatedPartSizes() throws {
        let record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .backingUp)
        try FileManager.default.createDirectory(at: record.archiveDirectory, withIntermediateDirectories: true)
        let first = record.archiveBase.appendingPathExtension("001")
        let second = record.archiveBase.appendingPathExtension("002")
        try Data(repeating: 7, count: 1024 * 1024).write(to: first)
        try Data(repeating: 8, count: 12345).write(to: second)
        let pipe = Pipe(), child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/dd")
        child.arguments = ["if=" + first.path, "bs=1"]; child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer {
            if child.isRunning { child.terminate() }
            try? pipe.fileHandleForReading.close(); try? pipe.fileHandleForWriting.close()
            child.waitUntilExit()
        }
        let reading = expectation(description: "actual archive descriptor")
        let writing = expectation(description: "current created volume")
        let lock = NSLock()
        var readSeen = false, writeSeen = false
        let reader = MigrationArchiveActivityMonitor(record: record, process: child, parts: [first, second]) { value in
            lock.lock(); defer { lock.unlock() }
            if !readSeen, value.name == first.lastPathComponent, value.partIndex == 1, value.partCount == 2 {
                readSeen = true; reading.fulfill()
            }
        }
        let writer = MigrationArchiveActivityMonitor(record: record, process: child, partSize: 1024 * 1024) { value in
            lock.lock(); defer { lock.unlock() }
            if !writeSeen, value.name == second.lastPathComponent, value.partIndex == 2, value.bytes == 12345 {
                writeSeen = true; writing.fulfill()
            }
        }
        wait(for: [reading, writing], timeout: 4)
        reader.stop(); writer.stop()
    }
}

extension StorageMigrationTests {
    func testPersistedBaselineReusedAcrossRestartAndChangedSourceRejected() throws {
        var record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .copying)
        let baseline = try MigrationManifest.baseline(request.source, record: record, budget: .testing(), progress: { _, _ in }, check: {})
        let reference = try baseline.index.reference()
        XCTAssertEqual(try MigrationManifest.inventory(request.source, record: record, budget: .testing(), check: {}).index.reference(), reference)
        record.isResuming = true
        XCTAssertEqual(try MigrationManifest.baseline(request.source, record: record, budget: .testing(), progress: { _, _ in }, check: {}).index.reference(), reference)
        let other = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .copying)
        XCTAssertThrowsError(try MigrationManifest.open(reference, record: other))
        try Data("changed".utf8).write(to: request.source.appendingPathComponent("nested/database"))
        XCTAssertThrowsError(try MigrationManifest.baseline(request.source, record: record, budget: .testing(), progress: { _, _ in }, check: {}))
    }
}

extension StorageMigrationTests {
    func testAppleDeveloperCopyKeepsOriginalUntilUserValidatesXcodeAndSimulator() async throws {
        applications.allowProfiles = true
        let selected = MigrationRequest(application: .init(name: "Xcode", bundleIdentifier: MigrationProfile.developerData.bundleIdentifier!, path: request.application.path), sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.targetRoot, profile: .developerData, transferMethod: .direct)
        let worker = engine()
        let record = try await worker.migrate(worker.prepare(selected))
        XCTAssertEqual(record.phase, .completed)
        XCTAssertEqual(record.awaitingApplicationValidation, true)
        XCTAssertFalse(record.originalRemoved)
        XCTAssertEqual(try content(record.original), "valuable data")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: record.source.path), record.destination.path)
        XCTAssertEqual(try content(record.backup), "valuable data")
        XCTAssertTrue(record.message?.contains("Xcode") == true)
        // Building a project legitimately modifies the external runtime tree.
        try Data("new build".utf8).write(to: record.destination.appendingPathComponent("nested/database"))
        let cleaned = try await worker.confirmApplicationValidation(record)
        XCTAssertTrue(cleaned.originalRemoved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cleaned.original.path))
        XCTAssertEqual(try content(cleaned.source), "new build")
        XCTAssertEqual(try content(cleaned.backup), "valuable data")
    }

    func testAppleDeveloperValidationRefusesDamagedBackupWithoutRemovingOriginal() async throws {
        applications.allowProfiles = true
        let selected = MigrationRequest(application: .init(name: "Xcode", bundleIdentifier: MigrationProfile.developerData.bundleIdentifier!, path: request.application.path), sourceParent: request.sourceParent, directoryName: request.directoryName, targetRoot: request.targetRoot, profile: .developerData)
        let worker = engine()
        let record = try await worker.migrate(worker.prepare(selected))
        try Data("damaged".utf8).write(to: record.backup.appendingPathComponent("nested/database"))
        do { _ = try await worker.confirmApplicationValidation(record); XCTFail("Must retain original") } catch {}
        XCTAssertEqual(try content(record.original), "valuable data")
        XCTAssertFalse(try XCTUnwrap(journal.records().first).originalRemoved)
    }
}

extension StorageMigrationTests {
    func testAppleSelectionDefaultsToCopyAndScanPreservesManualTransferChoice() async throws {
        let candidate = MigrationCandidate(profile: .developerData, application: .init(name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", path: request.application.path), sourcePath: request.source.path, resolvedDataPath: request.source.path, state: .ready, estimatedBytes: 100, estimateIsPartial: false)
        let model = StorageMigrationViewModel(engine: engine(), discovery: MigrationBatchFixtureDiscovery(candidates: [candidate]), discoverDisks: { [] })
        model.scan(); try await waitUntilIdle(model)
        model.select(candidate)
        XCTAssertEqual(model.transferMethod, .direct)
        model.transferMethod = .sevenZip
        model.scan(); try await waitUntilIdle(model)
        XCTAssertEqual(model.transferMethod, .sevenZip)
    }
}
