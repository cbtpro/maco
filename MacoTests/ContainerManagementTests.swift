import Foundation
import XCTest
@testable import Maco

private let containerA = String(repeating: "a", count: 64)
private let containerB = String(repeating: "b", count: 64)
private func fixtureContainer(_ id: String = containerA, project: String = "demo") -> ContainerInstance {
    .init(id: id, name: "fixture-" + String(id.prefix(4)), image: "alpine:fixture", state: "exited", status: "Exited (0)", project: project, service: "web", ports: "")
}
private actor FixtureContainerAdapter: ContainerEngineAdapting {
    var environment = ContainerEnvironment(id: "fixture", name: "fixture", kind: "Docker", endpoint: "unix:///fixture.sock", isCurrent: true, isLocal: true)
    var values = [fixtureContainer(), fixtureContainer(containerB)]
    var truncated = false
    var calls: [String] = []
    func environments() async throws -> [ContainerEnvironment] { [environment] }
    func snapshot(_ environment: ContainerEnvironment, metrics: Bool) async throws -> ContainerSnapshot { .init(updatedAt: Date(), containers: values, truncated: truncated) }
    func logs(_ environment: ContainerEnvironment, id: String) async throws -> ContainerLog { .init(containerID: id, text: "fixture", updatedAt: Date(), truncated: false) }
    func space(_ environment: ContainerEnvironment) async throws -> ContainerSpaceReport { .init(updatedAt: Date(), categories: [], notices: []) }
    func cleanupPreview(_ environment: ContainerEnvironment) async throws -> ContainerCleanupPreview { .init(updatedAt: Date(), candidates: [], categories: [], retainedVolumeCount: 2, notices: []) }
    func lifecycle(_ environment: ContainerEnvironment, action: ContainerRequest.Lifecycle, id: String) async throws { calls.append(id); try await Task.sleep(nanoseconds: 80_000_000) }
    func setTruncated() { truncated = true }
}
private final class FixtureContainerRunner: BoundedProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    let failInspection: Bool
    init(failInspection: Bool = false) { self.failInspection = failInspection }
    private var captured: [([String], [String:String])] = []
    var calls: [([String], [String:String])] { lock.lock(); defer { lock.unlock() }; return captured }
    func run(executable: URL, arguments: [String], environment: [String : String], timeout: TimeInterval, maximumBytes: Int, keepTail: Bool) throws -> BoundedProcessOutput {
        lock.lock(); captured.append((arguments,environment)); lock.unlock()
        if failInspection && arguments.contains("inspect") { return .init(stdout: Data(), stderr: Data("container changed".utf8), status: 1, truncated: false) }
        let text: String
        if arguments.first == "context" { text = #"{"Name":"desktop-linux","DockerEndpoint":"unix:///fixture.sock","Current":true,"Description":"Docker Desktop"}"# + "\n" + #"{"Name":"remote","DockerEndpoint":"ssh://user:secret@host","Current":false}"# }
        else if arguments.contains("ps") { text = "{\"id\":\"\(containerA)\",\"name\":\"fixture\",\"image\":\"alpine:fixture\",\"state\":\"running\",\"status\":\"Up 1 minute\",\"project\":\"demo\",\"service\":\"web\",\"ports\":\"8080->80/tcp\"}" }
        else if arguments.contains("inspect") { text = "{\"id\":\"\(containerA)\",\"imageID\":\"sha256:used\",\"health\":\"unhealthy\",\"exitCode\":0,\"restartCount\":4,\"oomKilled\":true,\"mounts\":[{\"Type\":\"volume\",\"Name\":\"fixture-data\",\"Source\":\"/engine/volume\",\"Destination\":\"/data\",\"RW\":true}]}" }
        else if arguments.contains("stats") { text = "{\"ID\":\"\(containerA)\",\"CPUPerc\":\"125.0%\",\"MemUsage\":\"32MiB / 1GiB\",\"MemPerc\":\"3.1%\",\"NetIO\":\"0B / 0B\",\"BlockIO\":\"0B / 0B\",\"PIDs\":\"3\"}" }
        else if arguments.contains("df") { text = #"{"Type":"Local Volumes","TotalCount":"2","Active":"1","Size":"10MB","Reclaimable":"5MB (50%)"}"# }
        else if arguments.contains("volume") { text = "fixture-one\nfixture-two\n" }
        else if arguments.contains("image") { text = #"{"ID":"sha256:used","Repository":"used","Tag":"v1"}"# + "\n" + #"{"ID":"sha256:unused","Repository":"unused","Tag":"v1"}"# }
        else if arguments.contains("logs") { text = "fixture log" }
        else { text = "ok" }
        return .init(stdout: Data(text.utf8), stderr: Data(), status: 0, truncated: false)
    }
}
final class ContainerManagementTests: XCTestCase {
    var root: URL!
    override func setUpWithError() throws { root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("MacoContainerTests-" + UUID().uuidString); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    private func worker(_ adapter: FixtureContainerAdapter) -> ContainerWorker { .init(adapter: adapter, store: .init(directory: root), log: OperationLog(directory: root.appendingPathComponent("Logs"))) }
    func request(_ id: UUID = UUID(), ids: [String] = [containerA], project: String? = nil) -> ContainerRequest { .init(action: .lifecycle, environmentID: "fixture", containerIDs: ids, project: project, lifecycle: .start, operationID: id, confirmed: true, owner: "fixture") }
    func done(_ worker: ContainerWorker) async throws -> ContainerJob {
        for _ in 0..<150 {
            if let job = try await worker.request(.init(action: .jobs)).jobs?.first, ["completed","failed","interrupted"].contains(job.state) { return job }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw ContainerFailure("fixture timeout")
    }
    func testUnitsPercentAndHostDiskSparseAllocationAreDistinct() throws {
        XCTAssertEqual(ContainerDecoding.size("1.5GiB"), 1610612736)
        XCTAssertEqual(ContainerDecoding.size("2GB (25%)"), 2_000_000_000)
        XCTAssertNil(ContainerDecoding.size("unknown")); XCTAssertNil(ContainerDecoding.size("999999999999999999999TB"))
        XCTAssertEqual(ContainerDecoding.percent("125.4%"), 125.4); XCTAssertNil(ContainerDecoding.percent("NaN"))
        let directory = root.appendingPathComponent("Library/Containers/com.docker.docker/Data/vms/0/data")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("Docker.raw"); FileManager.default.createFile(atPath: file.path, contents: Data())
        let handle = try FileHandle(forWritingTo: file); try handle.truncate(atOffset: 16 * 1024 * 1024); try handle.close()
        let result = try XCTUnwrap(DockerContainerAdapter.dockerDiskImage(home: root))
        XCTAssertEqual(result.logicalBytes, 16 * 1024 * 1024); XCTAssertLessThan(result.allocatedBytes, result.logicalBytes)
    }
    func testInvalidIDsAndUnknownActionsAreRejected() throws {
        for id in ["-a", "../data", containerA + "; rm", String(repeating:"x",count:64), "abc"] { XCTAssertFalse(ContainerDecoding.validID(id)) }
        XCTAssertTrue(ContainerDecoding.validID(containerA))
        XCTAssertThrowsError(try ContainerWire.decode(ContainerRequest.self, Data(#"{"action":"exec"}"#.utf8)))
        XCTAssertThrowsError(try ContainerWire.decode(ContainerRequest.self, Data(#"{"action":"lifecycle","lifecycle":"delete"}"#.utf8)))
    }
    func testDockerAdapterParsesDetailsMetricsAndPinsHostWithoutChangingContext() async throws {
        let runner = FixtureContainerRunner(), home = root!
        let adapter = DockerContainerAdapter(runner: runner, executable: { URL(fileURLWithPath:"/fixture/docker") }, home: home)
        let environments = try await adapter.environments()
        XCTAssertEqual(environments.count, 2); XCTAssertFalse(environments[1].isLocal); XCTAssertFalse(environments[1].endpoint.contains("secret"))
        let snapshot = try await adapter.snapshot(environments[0], metrics: true)
        XCTAssertEqual(snapshot.containers.first?.health, "unhealthy"); XCTAssertEqual(snapshot.containers.first?.mounts.first?.name, "fixture-data")
        XCTAssertEqual(snapshot.metrics.first?.cpuPercent, 125); XCTAssertEqual(snapshot.metrics.first?.memoryBytes, 33554432)
        XCTAssertEqual(snapshot.containers.first?.issues.count, 3)
        try await adapter.lifecycle(environments[0], action: .stop, id: containerA)
        let arguments = try XCTUnwrap(runner.calls.last?.0)
        XCTAssertEqual(Array(arguments.prefix(2)), ["--host","unix:///fixture.sock"])
        XCTAssertTrue(arguments.contains("stop")); XCTAssertFalse(runner.calls.contains { $0.0.contains("use") })
        for call in runner.calls { XCTAssertNil(call.1["DOCKER_HOST"]); XCTAssertNil(call.1["DOCKER_CONTEXT"]); XCTAssertEqual(call.1["HOME"],home.path) }
        do { try await adapter.lifecycle(environments[0], action:.start,id:"--all"); XCTFail("invalid id") } catch {}
    }
    func testCleanupPreviewKeepsVolumesAndExcludesReferencedImages() async throws {
        let runner = FixtureContainerRunner(), adapter = DockerContainerAdapter(runner: runner, executable: { URL(fileURLWithPath:"/fixture/docker") }, home: root)
        let environment = try await adapter.environments()[0]
        let preview = try await adapter.cleanupPreview(environment)
        XCTAssertEqual(preview.retainedVolumeCount, 2)
        XCTAssertEqual(preview.candidates.map(\.id), ["sha256:unused"])
        XCTAssertFalse(runner.calls.contains { call in call.0.contains("prune") || call.0.contains("rm") })
    }
    func testIncompleteInspectionPreservesListAndDoesNotGuessUnusedImages() async throws {
        let runner = FixtureContainerRunner(failInspection: true)
        let adapter = DockerContainerAdapter(runner: runner, executable: { URL(fileURLWithPath: "/fixture/docker") }, home: root)
        let environment = try await adapter.environments()[0]
        let snapshot = try await adapter.snapshot(environment, metrics: false)
        XCTAssertEqual(snapshot.containers.count, 1); XCTAssertFalse(snapshot.warnings.isEmpty)
        let preview = try await adapter.cleanupPreview(environment)
        XCTAssertTrue(preview.candidates.isEmpty)
    }
    func testLifecycleRequiresConfirmationAndExactProjectMembership() async throws {
        let adapter = FixtureContainerAdapter(), worker = worker(adapter)
        var value = request(); value.confirmed = false
        do { _ = try await worker.request(value); XCTFail("missing consent") } catch {}
        do { _ = try await worker.request(request(ids:[containerA],project:"demo")); XCTFail("incomplete project") } catch {}
        let calls = await adapter.calls; XCTAssertTrue(calls.isEmpty)
        let response = try await worker.request(request(ids:[containerA,containerB],project:"demo"))
        XCTAssertEqual(response.jobs?.first?.containerIDs.count,2)
        let result = try await done(worker); XCTAssertEqual(result.state,"completed"); XCTAssertEqual(result.completed,2)
    }
    func testIdempotentRetryDoesNotRepeatActionsAndConflictingReuseFails() async throws {
        let adapter = FixtureContainerAdapter(), worker = worker(adapter), operation = UUID()
        _ = try await worker.request(request(operation))
        let running = try await worker.request(request(operation))
        XCTAssertEqual(running.jobs?.first?.id,operation)
        let result = try await done(worker); XCTAssertEqual(result.state,"completed")
        _ = try await worker.request(request(operation))
        let calls = await adapter.calls; XCTAssertEqual(calls,[containerA])
        do { _ = try await worker.request(request(operation,ids:[containerB])); XCTFail("conflicting reuse") } catch {}
    }
    func testActiveLeasePreventsConcurrentJobsAcrossWorkerInstances() async throws {
        let adapter = FixtureContainerAdapter(), first = worker(adapter), second = worker(adapter)
        _ = try await first.request(request(ids:[containerA,containerB]))
        do { _ = try await second.request(request(ids:[containerB])); XCTFail("concurrent writer") } catch {}
        let result = try await done(first); XCTAssertEqual(result.completed,2)
    }
    func testTruncatedProjectCannotStartPartialSet() async throws {
        let adapter=FixtureContainerAdapter(); await adapter.setTruncated(); let worker=worker(adapter)
        do { _ = try await worker.request(request(ids:[containerA,containerB],project:"demo")); XCTFail("partial project") } catch {}
        let calls = await adapter.calls; XCTAssertTrue(calls.isEmpty)
    }
    func testRecoveryMarksInterruptedWorkWithoutReplayingIt() throws {
        let store = ContainerJobStore(directory: root)
        let value = ContainerJob(id: UUID(), environmentID:"fixture",action:"stop",containerIDs:[containerA],owner:"fixture",createdAt:Date(),state:"running")
        try store.save([value])
        var lease: ContainerJobLease? = try ContainerJobLease(directory:root)
        XCTAssertEqual(try store.recoverInterrupted().first?.state,"running")
        withExtendedLifetime(lease) {}; lease=nil
        XCTAssertEqual(try store.recoverInterrupted().first?.state,"interrupted")
        XCTAssertEqual(try store.load().first?.id,value.id)
    }
    func testCorruptJobFileIsPreserved() throws {
        let store=ContainerJobStore(directory:root),data=Data("bad".utf8);try data.write(to:store.file)
        XCTAssertThrowsError(try store.load());XCTAssertEqual(try Data(contentsOf:store.file),data)
    }
    func testBoundedRunnerHandlesLargeOutputAndTimeout() throws {
        let runner=BoundedProcessRunner(),environment=["PATH":"/usr/bin:/bin"]
        let args=["%s",String(repeating:"x",count:20_000)]
        XCTAssertThrowsError(try runner.run(executable:URL(fileURLWithPath:"/usr/bin/printf"),arguments:args,environment:environment,timeout:2,maximumBytes:1024,keepTail:false))
        let result=try runner.run(executable:URL(fileURLWithPath:"/usr/bin/printf"),arguments:args,environment:environment,timeout:2,maximumBytes:1024,keepTail:true)
        XCTAssertTrue(result.truncated);XCTAssertLessThanOrEqual(result.stdout.count+result.stderr.count,1024)
        let start=Date()
        XCTAssertThrowsError(try runner.run(executable:URL(fileURLWithPath:"/bin/sleep"),arguments:["5"],environment:environment,timeout:0.05,maximumBytes:1024,keepTail:false))
        XCTAssertLessThan(Date().timeIntervalSince(start),1.5)
    }
}

private actor FixtureContainerProvider: ContainerProviding {
    var requests: [ContainerRequest] = []
    let environments = [ContainerEnvironment(id:"one",name:"one",kind:"Docker",endpoint:"unix:///one.sock",isCurrent:true,isLocal:true),ContainerEnvironment(id:"two",name:"two",kind:"Docker",endpoint:"unix:///two.sock",isCurrent:false,isLocal:true)]
    func request(_ request: ContainerRequest) async throws -> ContainerResponse {
        requests.append(request)
        switch request.action {
        case .environments: return .init(environments: environments)
        case .snapshot:
            try await Task.sleep(nanoseconds: 120_000_000)
            return .init(snapshot:.init(updatedAt:Date(),containers:[fixtureContainer(),fixtureContainer(containerB)]))
        case .lifecycle: return .init(jobs:[])
        default: return .init()
        }
    }
}
@MainActor final class ContainerViewModelTests: XCTestCase {
    func testContextSwitchDiscardsOldResponse() async throws {
        let service=FixtureContainerProvider(),model=ContainerViewModel(service:service)
        await model.discover();XCTAssertEqual(model.environmentID,"one")
        let refresh=Task { await model.refresh() }
        try await Task.sleep(nanoseconds:30_000_000)
        model.environmentID="two"
        await refresh.value
        XCTAssertNil(model.snapshot)
    }
    func testTaskPagePollsDurableResultsWithoutWaitingForMetrics() async throws {
        let service = FixtureContainerProvider(), model = ContainerViewModel(service: service)
        await model.discover(); model.page = "jobs"; await model.refresh(); model.page = "space"; await model.refresh()
        let requests = await service.requests
        XCTAssertTrue(requests.contains { $0.action == .jobs })
        XCTAssertFalse(requests.contains { $0.action == .snapshot })
    }
    func testProjectActionReviewsAllMembersAndBindsOperationID() async throws {
        let service=FixtureContainerProvider(),model=ContainerViewModel(service:service)
        await model.discover();await model.refresh()
        model.query="aaaa" // search matches one container, whole-project action still reviews both
        XCTAssertEqual(model.projects.first?.count, 2)
        model.propose(.stop,project:"demo")
        let proposal=try XCTUnwrap(model.pending)
        XCTAssertEqual(Set(proposal.ids),Set([containerA,containerB]))
        await model.submit()
        let requests=await service.requests
        let operation=try XCTUnwrap(requests.last { $0.action == .lifecycle })
        XCTAssertEqual(operation.operationID,proposal.id);XCTAssertEqual(operation.owner,"native")
        XCTAssertTrue(operation.confirmed == true);XCTAssertEqual(model.page,"jobs");XCTAssertNil(model.pending)
    }
}
