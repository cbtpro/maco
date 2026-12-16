#if DEBUG
import AppKit
import SwiftUI
import XCTest
@testable import Maco

/// Explicitly selected asset-generation test: renders actual SwiftUI with synthetic preview data.
/// No Calendar/Keychain/XPC/directory authorization is invoked by these fixtures.
private actor ScreenshotMetrics: BackgroundMetricsProviding {
    private var sequence: UInt32 = 0
    func fetch() async throws -> BackgroundSystemSnapshot {
        sequence += 1
        return .init(timestamp: Date(), workerPID: 1, cpuTicks: [sequence * 25, sequence * 5, sequence * 70, 0],
            physicalMemory: 16_000_000_000, activeMemory: 7_200_000_000, diskCapacity: 1_000_000_000_000,
            diskAvailable: 480_000_000_000, loadAverage: 1.2)
    }
}
@MainActor
final class AppStoreScreenshotTests: XCTestCase {
    func testRenderProductPagesWithSyntheticData() async throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("Maco-AppStore-Screenshots")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        UserDefaults.standard.set(false, forKey: ComponentDebugSettings.key)
        for section: AppSection in [.overview, .calendar, .gantt] {
            let coordinator = AppCoordinator(); coordinator.selection = section
            let monitor = SystemMonitorViewModel(provider: ScreenshotMetrics())
            await monitor.refresh(); await monitor.refresh()
            let root = RootView(coordinator: coordinator, overviewProvider: PreviewFixtures.overview(), overviewMonitor: monitor,
                networkStore: PreviewFixtures.network(), calendarModel: PreviewFixtures.calendar(), reminderModel: PreviewFixtures.reminders())
                .frame(width: 1440, height: 900).environment(\.colorScheme, .light)
                .environment(\.locale, Locale(identifier: "zh_CN"))
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .aqua); window.contentView = host
            window.layoutIfNeeded()
            try await Task.sleep(nanoseconds: 600_000_000)
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            let destination = output.appendingPathComponent(section.rawValue + ".png")
            try data.write(to: destination)
            XCTAssertGreaterThan(data.count, 10_000)
            print("App Store UI asset (synthetic data): " + destination.path)
            window.orderOut(nil)
        }
    }
}
#endif
