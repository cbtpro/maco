import Darwin
import XCTest
@testable import Maco

final class MigrationProcessInspectionTests: XCTestCase {
    private func api(_ results: [Int32: (String?, Int32)]) -> MigrationDescriptorAPI {
        let descriptors = results.keys.sorted().map { proc_fdinfo(proc_fd: $0, proc_fdtype: UInt32(PROX_FDTYPE_VNODE)) }
        let size = descriptors.count * MemoryLayout<proc_fdinfo>.stride
        return .init(list: { _, buffer, capacity in
            if let buffer { descriptors.withUnsafeBytes { bytes in _ = memcpy(buffer, bytes.baseAddress!, min(Int(capacity), size)) } }
            return (Int32(size), 0)
        }, path: { _, fd in
            let value = results[fd] ?? (nil, EIO)
            return (value.0, value.1)
        })
    }
    func testDeniedDescriptorDoesNotHideActualSourceUseLaterInSameProcess() {
        let value = MigrationOpenFileInspector.inspect(pid: 123, executable: "/fixture/node", sourcePath: "/fixture/source",
            api: api([3: (nil, EPERM), 4: ("/fixture/source/model", 0), 5: (nil, EPERM)]))
        XCTAssertEqual(value.blocker, "file:node")
        XCTAssertEqual(value.issues.count, 1)
        XCTAssertEqual(value.issues.first?.descriptor, 3)
        XCTAssertEqual(value.issues.first?.errorCode, EPERM)
        XCTAssertFalse(MigrationProcessCheckReport(issues: value.issues).canProceed)
    }
    func testPermissionErrorsAreUnknownAndDoNotClaimDirectoryIsOccupied() {
        let value = MigrationOpenFileInspector.inspect(pid: 123, executable: "/System/Service", sourcePath: "/fixture/source",
            api: api([3: (nil, EACCES), 4: ("/fixture/source-other/file", 0)]))
        XCTAssertNil(value.blocker)
        let report = MigrationProcessCheckReport(checkedProcesses: 1, issues: value.issues)
        XCTAssertFalse(report.canProceed)
        XCTAssertTrue(report.failureMessage.contains("123"))
        XCTAssertTrue(report.failureMessage.contains("Service"))
        XCTAssertTrue(report.failureMessage.contains(L10n.tr("以下进程检查未完成，尚不能认定它们占用了迁移目录：")))
        XCTAssertFalse(report.failureMessage.contains(L10n.tr("已确认的目录占用：")))
    }
    func testClosedDescriptorsAndExitedProcessesAreNotFalseBlockers() {
        let value = MigrationOpenFileInspector.inspect(pid: 123, executable: "fixture", sourcePath: "/fixture/source",
            api: api([3: (nil, EBADF), 4: (nil, ENOENT), 5: (nil, ESRCH)]))
        XCTAssertNil(value.blocker); XCTAssertTrue(value.issues.isEmpty)
        let gone = MigrationDescriptorAPI(list: { _, _, _ in (0, ESRCH) }, path: { _, _ in XCTFail("Exited process must not be read"); return (nil, EIO) })
        XCTAssertTrue(MigrationOpenFileInspector.inspect(pid: 123, executable: "fixture", sourcePath: "/fixture/source", api: gone).issues.isEmpty)
    }
    func testMalformedOrUnexplainedReadCannotBecomeSuccessfulEmptyInspection() {
        let failing = MigrationDescriptorAPI(list: { _, _, _ in (-1, 0) }, path: { _, _ in (nil, 0) })
        XCTAssertEqual(MigrationOpenFileInspector.inspect(pid: 123, executable: "fixture", sourcePath: "/fixture/source", api: failing).issues.first?.errorCode, EIO)
        let missingPath = MigrationOpenFileInspector.inspect(pid: 123, executable: "fixture", sourcePath: "/fixture/source", api: api([3: (nil, 0)]))
        XCTAssertEqual(missingPath.issues.first?.errorCode, EIO)
        let malformed = MigrationDescriptorAPI(list: { _, _, _ in (1, 0) }, path: { _, _ in (nil, 0) })
        XCTAssertFalse(MigrationOpenFileInspector.inspect(pid: 123, executable: "fixture", sourcePath: "/fixture/source", api: malformed).issues.isEmpty)
    }
    func testGrowingDescriptorListRetriesButDoesNotLoopForever() {
        var reads = 0
        let growing = MigrationDescriptorAPI(list: { _, buffer, size in
            if buffer == nil { return (Int32(MemoryLayout<proc_fdinfo>.stride), 0) }
            reads += 1
            return (size, 0)
        }, path: { _, _ in XCTFail("Truncated buffers must not be inspected"); return (nil, EIO) })
        let value = MigrationOpenFileInspector.inspect(pid: 123, executable: "fixture", sourcePath: "/source", api: growing)
        XCTAssertEqual(reads, 3)
        XCTAssertEqual(value.issues.first?.stage, .changingDescriptors)
    }
    func testWireReportRetainsBothKindsOfResultsAndRejectsUnknownVersions() throws {
        let conflict = MigrationProcessConflict(pid: 4, process: "node", executable: "/fixture/node", application: "Fixture", reason: "打开了迁移目录中的文件")
        let issue = MigrationProcessInspectionIssue(pid: 5, executable: "/System/Agent", stage: .descriptorPath, descriptor: 3, errorCode: EPERM)
        let value = MigrationProcessCheckReport(checkedProcesses: 40, conflicts: [conflict], issues: [issue])
        XCTAssertEqual(try MigrationProcessCheckReport.decodeResponse(value.encodedResponse()), value)
        XCTAssertFalse(value.canProceed)
        XCTAssertTrue(value.failureMessage.contains("node")); XCTAssertTrue(value.failureMessage.contains("Agent"))
        XCTAssertTrue(try MigrationProcessCheckReport.decodeResponse(nil).canProceed)
        let legacy = "busy-json:" + String(decoding: try JSONEncoder().encode([conflict]), as: UTF8.self)
        XCTAssertEqual(try MigrationProcessCheckReport.decodeResponse(legacy).conflicts, [conflict])
        var future = value; future.version = 2
        XCTAssertThrowsError(try MigrationProcessCheckReport.decodeResponse(future.encodedResponse()))
        XCTAssertThrowsError(try MigrationProcessCheckReport.decodeResponse("process-report:garbage"))
        XCTAssertThrowsError(try MigrationProcessCheckReport.decodeResponse("busy-json:[]"))
    }
    func testLargeReportsAreBoundedWithoutAllowingMigration() throws {
        let issues = (0..<64).map { MigrationProcessInspectionIssue(pid: Int32($0), executable: "/" + String(repeating: "x", count: 4000), stage: .descriptorPath, descriptor: 3, errorCode: EPERM) }
        let wire = try MigrationProcessCheckReport(issues: issues).encodedResponse()
        XCTAssertLessThan(wire.utf8.count, 128 * 1024)
        let value = try MigrationProcessCheckReport.decodeResponse(wire)
        XCTAssertTrue(value.truncated); XCTAssertFalse(value.canProceed)
    }
    @MainActor
    func testReadOnlyModelUsesReaderWithoutLaunchingMigrationOrQuittingApps() async throws {
        let request = MigrationRequest(application: .init(name: "Fixture", bundleIdentifier: "fixture", path: ""),
            sourceParent: .init(path: "/fixture", bookmark: nil), directoryName: "source", targetRoot: .init(path: "/target", bookmark: nil))
        var reads = 0
        let model = MigrationProcessInspectionModel(reader: { value in
            reads += 1; XCTAssertEqual(value.source.path, "/fixture/source")
            return .init(checkedProcesses: 7)
        })
        model.check(request)
        XCTAssertTrue(model.checking)
        model.check(request)
        for _ in 0..<100 where model.checking { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertFalse(model.checking); XCTAssertEqual(reads, 1)
        XCTAssertEqual(model.report?.checkedProcesses, 7)
        XCTAssertNotNil(model.timestamp)
        model.reset(); XCTAssertNil(model.report); XCTAssertNil(model.source)
    }
    func testOnlyVerifiedProtectedSystemVnodeDenialsAreAdvisory() throws {
        let agent = "/usr/libexec/routined"
        func issue(_ path: String, _ stage: MigrationProcessInspectionIssue.Stage = .descriptorPath, _ error: Int32 = EPERM) -> MigrationProcessInspectionIssue {
            .init(pid: 9, executable: path, stage: stage, descriptor: 4, errorCode: error)
        }
        XCTAssertTrue(MigrationSystemProcessPolicy.isAdvisory(issue(agent), trusted: true))
        XCTAssertFalse(MigrationSystemProcessPolicy.isAdvisory(issue(agent), trusted: false))
        XCTAssertFalse(MigrationSystemProcessPolicy.isAdvisory(issue("/tmp/routined"), trusted: true))
        XCTAssertFalse(MigrationSystemProcessPolicy.isAdvisory(issue(agent, .descriptors), trusted: true))
        XCTAssertFalse(MigrationSystemProcessPolicy.isAdvisory(issue(agent, .workingDirectory), trusted: true))
        XCTAssertFalse(MigrationSystemProcessPolicy.isAdvisory(issue(agent, .descriptorPath, EIO), trusted: true))
        var report = MigrationProcessCheckReport(advisories: [issue(agent)])
        XCTAssertTrue(report.canProceed)
        XCTAssertFalse(report.failureMessage.isEmpty)
        XCTAssertEqual(try MigrationProcessCheckReport.decodeResponse(report.encodedResponse()), report)
        report.conflicts = [.init(pid: 9, process: "routined", executable: agent, application: nil, reason: "打开了迁移目录中的文件")]
        XCTAssertFalse(report.canProceed)
        // Previous helper payloads remain readable without the optional advisory field.
        XCTAssertTrue(try MigrationProcessCheckReport.decodeResponse("process-report:{\"version\":1,\"checkedProcesses\":1,\"conflicts\":[],\"issues\":[],\"truncated\":false}").canProceed)
    }
    func testReadOnlyStorageObserverNeverExemptsWriteOrUnknownFlags() {
        var adapter = api([3: ("/fixture/source/file", 0)])
        adapter.flags = { _, _ in 1 } // kernel FREAD
        XCTAssertNil(MigrationOpenFileInspector.inspect(pid: 9, executable: "observer", sourcePath: "/fixture/source", api: adapter, readOnlySystemObserver: true).blocker)
        XCTAssertNotNil(MigrationOpenFileInspector.inspect(pid: 9, executable: "other", sourcePath: "/fixture/source", api: adapter).blocker)
        adapter.flags = { _, _ in 3 } // FREAD | FWRITE, not userspace O_RDWR
        XCTAssertNotNil(MigrationOpenFileInspector.inspect(pid: 9, executable: "observer", sourcePath: "/fixture/source", api: adapter, readOnlySystemObserver: true).blocker)
        adapter.flags = { _, _ in nil }
        XCTAssertNotNil(MigrationOpenFileInspector.inspect(pid: 9, executable: "observer", sourcePath: "/fixture/source", api: adapter, readOnlySystemObserver: true).blocker)
    }
    func testDeveloperStopSelectionIsExactAndDoesNotAcceptArbitraryServices() {
        let path = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/XPCServices/com.apple.CoreSimulator.CoreSimulatorService.xpc/Contents/MacOS/com.apple.CoreSimulator.CoreSimulatorService"
        XCTAssertTrue(MigrationSystemProcessPolicy.isDeveloperService(path, xcodePath: "/Applications/Xcode.app"))
        XCTAssertFalse(MigrationSystemProcessPolicy.isDeveloperService("/tmp/com.apple.CoreSimulator.CoreSimulatorService", xcodePath: "/Applications/Xcode.app"))
        XCTAssertFalse(MigrationSystemProcessPolicy.isDeveloperService(MigrationSystemProcessPolicy.storageObserver, xcodePath: "/Applications/Xcode.app"))
        XCTAssertFalse(MigrationSystemProcessPolicy.isDeveloperService("/usr/libexec/UserEventAgent", xcodePath: "/Applications/Xcode.app"))
    }

    func testSimulatorIdleRootDoesNotExemptDataFilesOrWritableHandles() {
        var adapter = api([3: ("/fixture/source/CoreSimulator", 0)])
        adapter.flags = { _, _ in 1 }
        let roots = ["/fixture/source/CoreSimulator"]
        XCTAssertNil(MigrationOpenFileInspector.inspect(pid: 9, executable: "service", sourcePath: "/fixture/source", api: adapter, readOnlyDirectoryRoots: roots).blocker)
        adapter = api([3: ("/fixture/source/CoreSimulator/Devices/data", 0)])
        adapter.flags = { _, _ in 1 }
        XCTAssertNotNil(MigrationOpenFileInspector.inspect(pid: 9, executable: "service", sourcePath: "/fixture/source", api: adapter, readOnlyDirectoryRoots: roots).blocker)
        adapter = api([3: ("/fixture/source/CoreSimulator", 0)])
        adapter.flags = { _, _ in 3 }
        XCTAssertNotNil(MigrationOpenFileInspector.inspect(pid: 9, executable: "service", sourcePath: "/fixture/source", api: adapter, readOnlyDirectoryRoots: roots).blocker)
        XCTAssertFalse(MigrationSystemProcessPolicy.isCoreSimulatorService("/tmp/CoreSimulatorService"))
    }

    func testNormalStopRequiresActualSourceUseAndProtectsSystemAndController() {
        let path = "/Applications/Tool.app/Contents/MacOS/worker"
        XCTAssertTrue(MigrationSystemProcessPolicy.canNormallyStop(pid: 123, executable: path, owner: "Tool", hasActualSourceUse: true))
        XCTAssertFalse(MigrationSystemProcessPolicy.canNormallyStop(pid: 123, executable: path, owner: "Tool", hasActualSourceUse: false))
        XCTAssertFalse(MigrationSystemProcessPolicy.canNormallyStop(pid: 123, executable: "/usr/libexec/routined", owner: nil, hasActualSourceUse: true))
        XCTAssertFalse(MigrationSystemProcessPolicy.canNormallyStop(pid: 123, executable: "/tmp/worker", owner: "Codex", hasActualSourceUse: true))
        XCTAssertFalse(MigrationSystemProcessPolicy.canNormallyStop(pid: getpid(), executable: path, owner: nil, hasActualSourceUse: true))
        XCTAssertFalse(MigrationSystemProcessPolicy.canNormallyStop(pid: 1, executable: path, owner: nil, hasActualSourceUse: true))
    }

}


extension MigrationProcessInspectionTests {
    func testDeveloperGUISelectionExcludesBundledBackgroundTools() {
        let xcode = "/Applications/Xcode.app"
        XCTAssertTrue(MigrationSystemProcessPolicy.isMainDeveloperApplication(xcode + "/Contents/MacOS/Xcode", bundleIdentifier: "com.apple.dt.Xcode", xcodePath: xcode))
        XCTAssertTrue(MigrationSystemProcessPolicy.isMainDeveloperApplication(xcode + "/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator", bundleIdentifier: "com.apple.iphonesimulator", xcodePath: xcode))
        XCTAssertFalse(MigrationSystemProcessPolicy.isMainDeveloperApplication(xcode + "/Contents/Developer/usr/bin/ibtoold", bundleIdentifier: "com.apple.dt.Xcode", xcodePath: xcode))
        XCTAssertFalse(MigrationSystemProcessPolicy.isMainDeveloperApplication("/Other/Xcode.app/Contents/MacOS/Xcode", bundleIdentifier: "com.apple.dt.Xcode", xcodePath: xcode))
    }
}
