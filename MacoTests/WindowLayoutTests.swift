import AppKit
import XCTest
@testable import Maco

final class WindowGeometryTests: XCTestCase {
    func testNewWindowCentersInsideUsableAreaRatherThanFullDisplay() {
        let visible = NSRect(x: 0, y: 80, width: 1512, height: 840)
        let frame = MacoWindowGeometry.fitted(NSRect(x: 0, y: 0, width: 1180, height: 780), to: visible, centered: true)
        XCTAssertEqual(frame.midX, visible.midX)
        XCTAssertEqual(frame.midY, visible.midY)
        XCTAssertTrue(visible.contains(frame))
    }
    func testLaptopWindowIsCappedToVisibleArea() {
        let visible = NSRect(x: 0, y: 60, width: 1280, height: 700)
        let frame = MacoWindowGeometry.fitted(NSRect(x: 2000, y: 2000, width: 1400, height: 900), to: visible, centered: true)
        XCTAssertEqual(frame, visible)
    }
    func testValidRestoredPositionAndUserSizeRemainUnchanged() {
        let visible = NSRect(x: 0, y: 70, width: 1512, height: 850)
        let saved = NSRect(x: 80, y: 130, width: 900, height: 650)
        XCTAssertEqual(MacoWindowGeometry.fitted(saved, to: visible, centered: false), saved)
    }
    func testPartialOffscreenRestorationKeepsSizeAndBringsControlsIntoView() {
        let visible = NSRect(x: -1920, y: -200, width: 1920, height: 1000)
        let saved = NSRect(x: -2100, y: 500, width: 900, height: 650)
        let fitted = MacoWindowGeometry.fitted(saved, to: visible, centered: false)
        XCTAssertEqual(fitted.size, saved.size)
        XCTAssertTrue(visible.contains(fitted))
    }
    func testScreenSelectionSupportsNegativeCoordinatesAndGreatestOverlap() {
        let screens = [NSRect(x: 0, y: 0, width: 1512, height: 900), NSRect(x: -1920, y: -200, width: 1920, height: 1000)]
        XCTAssertEqual(MacoWindowGeometry.screenIndex(for: NSRect(x: -900, y: 0, width: 1000, height: 700), visibleFrames: screens), 1)
        XCTAssertEqual(MacoWindowGeometry.screenIndex(for: NSRect(x: 100, y: 100, width: 1000, height: 700), visibleFrames: screens), 0)
    }
    func testDisconnectedDisplayIsNotMistakenForAvailableScreen() {
        let screens = [NSRect(x: 0, y: 60, width: 1280, height: 700)]
        XCTAssertNil(MacoWindowGeometry.screenIndex(for: NSRect(x: 2400, y: 1200, width: 900, height: 650), visibleFrames: screens))
    }
}

@MainActor
final class WindowPlacementTests: XCTestCase {
    func testManagedWindowRestoresUserFrameWithoutRecenteringOnEachOpen() throws {
        let name = "MacoWindowLayoutTest-" + UUID().uuidString
        defer { NSWindow.removeFrame(usingName: name) }
        let first = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        first.contentMaxSize = NSSize(width: 900, height: 600)
        first.isReleasedWhenClosed = false
        defer { first.close() }
        MacoWindowLayout.configure(first, autosaveName: name, minimumContentSize: NSSize(width: 640, height: 480))
        XCTAssertTrue(first.styleMask.contains(.resizable))
        XCTAssertGreaterThan(first.contentMaxSize.width, 900)
        XCTAssertGreaterThan(first.contentMaxSize.height, 600)
        guard let visible = first.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { throw XCTSkip("A display is required") }
        XCTAssertEqual(first.frame.midX, visible.midX, accuracy: 1)
        XCTAssertEqual(first.frame.midY, visible.midY, accuracy: 1)
        let wanted = NSRect(x: visible.minX + 30, y: visible.minY + 35, width: min(850, visible.width - 60), height: min(580, visible.height - 70))
        first.setFrame(wanted, display: false)
        first.saveFrame(usingName: name)
        first.setFrameAutosaveName("")
        let reopened = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        reopened.isReleasedWhenClosed = false
        defer { reopened.close() }
        MacoWindowLayout.configure(reopened, autosaveName: name, minimumContentSize: NSSize(width: 640, height: 480))
        XCTAssertEqual(reopened.frame.minX, wanted.minX, accuracy: 1)
        XCTAssertEqual(reopened.frame.minY, wanted.minY, accuracy: 1)
        XCTAssertEqual(reopened.frame.width, wanted.width, accuracy: 1)
        XCTAssertEqual(reopened.frame.height, wanted.height, accuracy: 1)
        reopened.setFrameAutosaveName("")
    }
}
