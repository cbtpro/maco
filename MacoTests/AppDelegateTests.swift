import AppKit
import XCTest
@testable import Maco

@MainActor
final class AppDelegateTests: XCTestCase {
    func testClosingLastWindowKeepsApplicationRunning() {
        XCTAssertFalse(AppDelegate().applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    }
}
