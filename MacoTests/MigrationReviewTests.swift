import XCTest
@testable import Maco

@MainActor
final class MigrationReviewTests: XCTestCase {
    func testVerifiedMigrationDistinguishesApplicationValidationFromFailures() {
        let request = MigrationRequest(application: .init(name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", path: ""),
            sourceParent: .init(path: "/Users/test/Library", bookmark: nil), directoryName: "Developer",
            targetRoot: .init(path: "/Volumes/External", bookmark: nil), profile: .developerData)
        var record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .completed)
        record.awaitingApplicationValidation = true
        record.message = L10n.tr(request.profile.validationMessageKey)
        for error in [nil, record.message] {
            let result = MigrationExecutionResult(record: record, error: error)
            XCTAssertTrue(result.awaitingApplicationValidation)
            XCTAssertTrue(result.needsAttention, "Cleanup still requires explicit approval")
            XCTAssertFalse(result.requiresRecheck, "Do not offer a fresh migration of an installed link")
            XCTAssertEqual(result.title, L10n.tr("文件迁移已验证，等待应用验证"))
        }
        let failure = MigrationExecutionResult(record: record, error: "External volume unavailable")
        XCTAssertFalse(failure.awaitingApplicationValidation)
        XCTAssertTrue(failure.requiresRecheck)
        record.originalCleanupStarted = true
        let interrupted = MigrationExecutionResult(record: record, error: "Directory not empty")
        XCTAssertTrue(interrupted.canResumeCleanup)
        XCTAssertFalse(interrupted.requiresRecheck)
        XCTAssertEqual(interrupted.title, L10n.tr("内置原件清理未完成"))
        XCTAssertFalse(MigrationExecutionResult(record: record, error: nil).awaitingApplicationValidation, "Interrupted cleanup needs recovery, not another application approval")
        record.originalCleanupStarted = false
        record.originalRemoved = true
        XCTAssertFalse(MigrationExecutionResult(record: record, error: nil).awaitingApplicationValidation)
    }
    func testResultKeepsConcreteFailureAndNeverClaimsIncompleteCleanupSucceeded() {
        let request = MigrationRequest(application: .init(name: "nvm", bundleIdentifier: "io.nvm", path: ""),
            sourceParent: .init(path: "/Users/test", bookmark: nil), directoryName: ".nvm",
            targetRoot: .init(path: "/Volumes/External", bookmark: nil), profile: .nvmVersions)
        var record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .rolledBack)
        let failure = "DeepSeek Harness（node，PID 34535；程序位于迁移目录内）"
        let result = MigrationExecutionResult(record: record, error: failure)
        XCTAssertTrue(result.needsAttention)
        XCTAssertEqual(result.message, failure)
        record.phase = .completed
        XCTAssertTrue(MigrationExecutionResult(record: record, error: nil).needsAttention)
        record.originalRemoved = true
        XCTAssertFalse(MigrationExecutionResult(record: record, error: nil).needsAttention)
        XCTAssertTrue(MigrationExecutionResult(record: record, error: failure).needsAttention)
    }

    func testRecheckReturnsToFirstStepAndRequiresNewAcknowledgment() {
        let review = MigrationReviewModel(items: [item()], revision: UUID())
        for _ in 0..<3 { review.next(currentRevision: review.revision, checking: false) }
        review.acknowledged = true
        review.restartChecks()
        XCTAssertEqual(review.step, .items)
        XCTAssertFalse(review.acknowledged)
        XCTAssertFalse(review.hasCommonCheck)
        XCTAssertFalse(review.canStart(currentRevision: review.revision, checking: false))
    }
    func testFirstPageRequiresCommonCheckBeforeAdvancing() {
        let review = MigrationReviewModel(items: [item()], revision: UUID(), checked: false)
        XCTAssertFalse(review.hasCommonCheck)
        XCTAssertFalse(review.canAdvance(currentRevision: review.revision, checking: false))
        review.acknowledged = true
        XCTAssertFalse(review.canStart(currentRevision: review.revision, checking: false))
        let revision = UUID()
        review.update(items: [item()], revision: revision)
        XCTAssertEqual(review.step, .items)
        XCTAssertTrue(review.hasCommonCheck)
        XCTAssertTrue(review.canAdvance(currentRevision: revision, checking: false))
        review.invalidateCommonCheck()
        XCTAssertFalse(review.acknowledged)
        XCTAssertFalse(review.canAdvance(currentRevision: revision, checking: false))
    }
    func testCommonCheckPreservesArchiveDraftAndRequiresTransferDifferencesBeforeFinalSteps() {
        let review = MigrationReviewModel(items: [item(method: .sevenZip)], revision: UUID(), checked: false)
        let revision = UUID()
        review.update(items: [item()], revision: revision)
        XCTAssertEqual(review.method, .sevenZip)
        XCTAssertTrue(review.hasCommonCheck)
        XCTAssertTrue(review.needsRecheck)
        review.next(currentRevision: revision, checking: false)
        XCTAssertEqual(review.step, .strategy)
        XCTAssertFalse(review.canAdvance(currentRevision: revision, checking: false))
    }
    private func item(method: MigrationTransferMethod = .direct, volume: MigrationArchiveVolume = .mib512, vendor: Bool = false, ai: Bool = false) -> MigrationReviewItem {
        .init(application: "Fixture", title: "Fixture data", source: "/fixture/source", target: "/fixture/external", bytes: 100, allocatedBytes: 80, requiredBytes: 300, files: 2, ignoredMetadata: 0, method: method, archiveVolume: volume, vendorOnly: vendor, applicationValidation: ai)
    }
    func testStartRequiresFinalStepAcknowledgmentAndCurrentRevision() {
        let revision = UUID(), review = MigrationReviewModel(items: [item()], revision: revision)
        review.acknowledged = true
        for step in [MigrationReviewModel.Step.items, .strategy, .stages] {
            XCTAssertEqual(review.step, step)
            XCTAssertFalse(review.canStart(currentRevision: revision, checking: false))
            review.next(currentRevision: revision, checking: false)
        }
        XCTAssertTrue(review.canStart(currentRevision: revision, checking: false))
        XCTAssertFalse(review.canStart(currentRevision: UUID(), checking: false))
        XCTAssertFalse(review.canStart(currentRevision: revision, checking: true))
        review.back()
        XCTAssertFalse(review.acknowledged)
        XCTAssertFalse(review.canStart(currentRevision: revision, checking: false))
    }
    func testChangingStrategyBlocksAdvanceUntilSuccessfulNewPreflight() {
        let first = UUID(), review = MigrationReviewModel(items: [item()], revision: first)
        review.next(currentRevision: first, checking: false)
        review.method = .sevenZip; review.archiveVolume = .gib1
        XCTAssertTrue(review.needsRecheck)
        review.next(currentRevision: first, checking: false)
        XCTAssertEqual(review.step, .strategy)
        review.back()
        review.next(currentRevision: nil, checking: false)
        XCTAssertEqual(review.step, .strategy)
        XCTAssertFalse(review.canAdvance(currentRevision: nil, checking: false))
        let second = UUID()
        review.update(items: [item(method: .sevenZip, volume: .gib1)], revision: second)
        XCTAssertFalse(review.needsRecheck)
        XCTAssertFalse(review.canAdvance(currentRevision: first, checking: false))
        XCTAssertTrue(review.canAdvance(currentRevision: second, checking: false))
    }
    func testRecheckResetsFinalApprovalAndEmptyReviewCannotStart() {
        let revision = UUID(), review = MigrationReviewModel(items: [item()], revision: revision)
        for _ in 0..<3 { review.next(currentRevision: revision, checking: false) }
        review.acknowledged = true
        review.update(items: [item()], revision: UUID())
        XCTAssertEqual(review.step, .strategy)
        XCTAssertFalse(review.acknowledged)
        let empty = MigrationReviewModel(items: [], revision: UUID())
        XCTAssertFalse(empty.canAdvance(currentRevision: empty.revision, checking: false))
        XCTAssertFalse(empty.canStart(currentRevision: empty.revision, checking: false))
    }
    func testStageDescriptionsMatchSelectedTransferAndVendorBoundaries() {
        let direct = item(), archive = item(method: .sevenZip), docker = item(vendor: true), ai = item(ai: true)
        XCTAssertEqual(direct.stages.dropFirst(), ArraySlice(MigrationStages.migrate(archive: false)))
        XCTAssertTrue(archive.stages.contains("创建 7z 分包"))
        XCTAssertFalse(direct.stages.contains("创建 7z 分包"))
        XCTAssertFalse(docker.stages.contains("切换原路径链接"))
        XCTAssertFalse(docker.stages.contains("清理内置原件"))
        XCTAssertEqual(Array(ai.stages.suffix(2)), ["验证应用并确认清理", "清理内置原件"])
        for value in [direct, archive, docker, ai] {
            for title in value.stages { XCTAssertFalse(value.strategy(for: title).isEmpty) }
        }
    }
    func testBatchSummaryAndDockerActionAreAccurate() {
        let review = MigrationReviewModel(items: [item(vendor: true)], revision: UUID())
        XCTAssertEqual(review.startTitle, L10n.tr("开始备份 Docker"))
        review.update(items: [item(), item(vendor: true)], revision: UUID())
        XCTAssertEqual(review.requiredBytes, 600)
        XCTAssertEqual(review.startTitle, L10n.tr("开始批量迁移"))
    }
}

extension MigrationReviewTests {
    func testAppleDevelopmentPlanRecommendsCopyAndIncludesApplicationValidation() {
        for profile: MigrationProfile in [.developerData, .xcodeData, .xcodeDerivedData, .xcodeArchives, .xcodeDeviceSupport] {
            XCTAssertEqual(profile.recommendedTransferMethod, .direct)
            let request = MigrationRequest(application: .init(name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", path: "/Applications/Xcode.app"), sourceParent: .init(path: "/Users/test/Library", bookmark: nil), directoryName: "Developer", targetRoot: .init(path: "/Volumes/External", bookmark: nil), profile: profile)
            XCTAssertTrue(profile.requiresApplicationValidation)
            XCTAssertTrue(profile.validationMessageKey.contains("Xcode"))
            XCTAssertFalse(profile.validationActionKey.contains("AI"))
            XCTAssertEqual(request.transferMethod, .direct)
        }
        XCTAssertFalse(MigrationProfile.npmCache.requiresApplicationValidation)
        XCTAssertEqual(MigrationProfile.npmCache.recommendedTransferMethod, .sevenZip)
        XCTAssertTrue(MigrationProfile.huggingFaceCache.requiresApplicationValidation)
    }
}
