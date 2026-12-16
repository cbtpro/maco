import XCTest
@testable import Maco

private actor ConnectionFixture: ContainerProviding {
    var failure: String?
    func setFailure(_ value: String?) { failure = value }
    func request(_ request: ContainerRequest) async throws -> ContainerResponse {
        switch request.action {
        case .environments: return .init(environments: [.init(id: "fixture", name: "fixture", kind: "Docker", endpoint: "unix:///fixture.sock", isCurrent: true, isLocal: true)])
        case .jobs: return .init(jobs: [])
        case .snapshot:
            if let failure { throw ContainerFailure(failure) }
            return .init(snapshot: .init(updatedAt: Date(), containers: []))
        default: return .init()
        }
    }
}
final class ContainerConnectionStateTests: XCTestCase {
    func testEngineDownAndSandboxDeniedAreDifferentStates() {
        XCTAssertEqual(ContainerConnectionState.classify("Cannot connect to the Docker daemon at unix:///fixture.sock. Is the docker daemon running?"), .notRunning)
        XCTAssertEqual(ContainerConnectionState.classify("dial unix /fixture.sock: connect: operation not permitted"), .sandboxDenied)
        XCTAssertEqual(ContainerConnectionState.classify("open /fixture/config.json: permission denied"), .permissionRequired)
        XCTAssertEqual(ContainerConnectionState.classify("未找到 Docker 客户端，请安装后重试。"), .clientMissing)
        XCTAssertEqual(ContainerConnectionState.classify("Temporary engine failure"), .unavailable)
    }
    @MainActor func testActionsRequireSuccessfulConnectionAndDisableAfterDisconnect() async {
        let service = ConnectionFixture(), model = ContainerViewModel(service: service)
        await model.discover()
        XCTAssertEqual(model.connectionState, .checking)
        XCTAssertFalse(model.canAct)
        await model.refresh()
        XCTAssertEqual(model.connectionState, .ready)
        XCTAssertTrue(model.canAct)
        await service.setFailure("dial unix /fixture.sock: connect: operation not permitted")
        await model.refresh()
        XCTAssertEqual(model.connectionState, .sandboxDenied)
        XCTAssertFalse(model.canAct)
        XCTAssertNotNil(model.snapshot) // Old rows may remain visible, but cannot authorize an action.
        await service.setFailure(nil)
        await model.refresh()
        XCTAssertTrue(model.canAct)
    }
    @MainActor func testExplicitStatusCheckWorksFromTaskPage() async {
        let model = ContainerViewModel(service: ConnectionFixture())
        await model.discover(); model.page = "jobs"
        await model.refresh(detectConnection: true)
        XCTAssertEqual(model.connectionState, .ready)
        model.environmentID = "different"
        XCTAssertEqual(model.connectionState, .unknown)
        XCTAssertFalse(model.canAct)
    }
}
