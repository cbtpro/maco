import ServiceManagement
import XCTest
@testable import Maco

@MainActor
final class LaunchAtLoginTests: XCTestCase {
    func testEnablingRegistersAndDisablingUnregisters() {
        let service = FakeLoginItemService()
        let controller = LaunchAtLoginController(service: service, observeActivation: false)
        XCTAssertFalse(controller.isRegistered)
        controller.setEnabled(true)
        XCTAssertEqual(service.registerCount, 1)
        XCTAssertEqual(controller.status, .enabled)
        XCTAssertTrue(controller.isRegistered)
        controller.setEnabled(false)
        XCTAssertEqual(service.unregisterCount, 1)
        XCTAssertFalse(controller.isRegistered)
        XCTAssertNil(controller.errorMessage)
    }

    func testApprovalStateCanBeCancelledAndSettingsOpenedWithoutRegisteringAgain() {
        let service = FakeLoginItemService()
        service.registeredStatus = .requiresApproval
        let controller = LaunchAtLoginController(service: service, observeActivation: false)
        controller.setEnabled(true)
        XCTAssertTrue(controller.isRegistered)
        XCTAssertTrue(controller.requiresApproval)
        controller.setEnabled(true)
        XCTAssertEqual(service.registerCount, 1)
        controller.openSettings()
        XCTAssertEqual(service.openSettingsCount, 1)
        controller.setEnabled(false)
        XCTAssertEqual(service.unregisterCount, 1)
        XCTAssertFalse(controller.requiresApproval)
    }

    func testErrorsRestoreActualSystemStatus() {
        let service = FakeLoginItemService()
        let controller = LaunchAtLoginController(service: service, observeActivation: false)
        service.fail = true
        controller.setEnabled(true)
        XCTAssertFalse(controller.isRegistered)
        XCTAssertNotNil(controller.errorMessage)
        service.fail = false
        controller.setEnabled(true)
        XCTAssertNil(controller.errorMessage)
        service.fail = true
        controller.setEnabled(false)
        XCTAssertTrue(controller.isRegistered)
        XCTAssertNotNil(controller.errorMessage)
    }

    func testExternalChangesAndRecreatedControllerUseSystemState() {
        let service = FakeLoginItemService()
        service.status = .enabled
        let controller = LaunchAtLoginController(service: service, observeActivation: false)
        XCTAssertTrue(controller.isRegistered)
        service.status = .requiresApproval
        controller.refresh()
        XCTAssertTrue(controller.requiresApproval)
        service.status = .notRegistered
        controller.refresh()
        XCTAssertFalse(controller.isRegistered)
        let reopened = LaunchAtLoginController(service: service, observeActivation: false)
        XCTAssertFalse(reopened.isRegistered)
        controller.setEnabled(false)
        XCTAssertEqual(service.unregisterCount, 0)
    }

    func testUnchangedSystemStateAfterOperationDoesNotPretendSuccess() {
        let service = FakeLoginItemService()
        service.registeredStatus = .notFound
        let controller = LaunchAtLoginController(service: service, observeActivation: false)
        controller.setEnabled(true)
        XCTAssertFalse(controller.isRegistered)
        XCTAssertNotNil(controller.errorMessage)
    }
}

@MainActor
private final class FakeLoginItemService: LoginItemManaging {
    var status: SMAppService.Status = .notRegistered
    var registeredStatus: SMAppService.Status = .enabled
    var fail = false
    var registerCount = 0
    var unregisterCount = 0
    var openSettingsCount = 0
    func register() throws {
        registerCount += 1
        if fail { throw CocoaError(.fileWriteNoPermission) }
        status = registeredStatus
    }
    func unregister() throws {
        unregisterCount += 1
        if fail { throw CocoaError(.fileWriteNoPermission) }
        status = .notRegistered
    }
    func openSettings() { openSettingsCount += 1 }
}
