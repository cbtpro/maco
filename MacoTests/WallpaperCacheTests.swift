import Darwin
import Foundation
import XCTest
@testable import Maco

final class WallpaperCacheTests: XCTestCase {
    private var root: URL!
    private var location: WallpaperCacheLocation!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("MacoWallpaper-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        location = .init(id: "fixture", name: "Fixture", path: root.path, requiresAdministrator: false)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    private func populate() throws {
        for (name, bytes) in [("video.MOV", 17), ("video.mp4", 23), ("entries.json", 5), ("thumbnail.jpg", 7), ("download.mov.part", 11)] {
            try Data(repeating: 1, count: bytes).write(to: root.appendingPathComponent(name))
        }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("nested"), withIntermediateDirectories: false)
        try Data(repeating: 0, count: 19).write(to: root.appendingPathComponent("nested/keep.mov"))
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("link.mov").path, withDestinationPath: root.appendingPathComponent("thumbnail.jpg").path)
    }
    func testScansOnlyShallowRegularVideos() throws {
        try populate()
        let value = try XCTUnwrap(WallpaperCacheCatalog.scan([location]).first)
        XCTAssertEqual(value.files, 2)
        XCTAssertEqual(value.bytes, 40)
        XCTAssertEqual(value.state, .available)
        XCTAssertGreaterThanOrEqual(value.allocatedBytes, 0)
    }
    func testMissingAndSymbolicLinkRootsCannotBeScanned() throws {
        let missing = WallpaperCacheLocation(id: "missing", name: "Missing", path: root.appendingPathComponent("missing").path, requiresAdministrator: false)
        XCTAssertEqual(WallpaperCacheCatalog.scan([missing]).first?.state, .missing)
        let link = root.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        let linked = WallpaperCacheLocation(id: "linked", name: "Link", path: link.path, requiresAdministrator: false)
        XCTAssertEqual(WallpaperCacheCatalog.scan([linked]).first?.state, .unreadable)
    }
    private func run(_ program: String, input: String? = nil, syntax: Bool = false) throws -> Int32 {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["--noprofile", "--norc"] + (syntax ? ["-n"] : []) + ["-c", program]
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        process.standardInput = pipe
        try process.run()
        if let input { try pipe.fileHandleForWriting.write(contentsOf: Data(input.utf8)) }
        try pipe.fileHandleForWriting.close()
        process.waitUntilExit()
        return process.terminationStatus
    }
    func testDecliningConfirmationPreservesAllFixtureFiles() throws {
        try populate()
        XCTAssertNotEqual(try run(WallpaperCacheCatalog.script(for: [location]), input: "NO\n"), 0)
        XCTAssertEqual(WallpaperCacheCatalog.scan([location]).first?.files, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("entries.json").path))
    }
    func testConfirmedFixtureCleanupPreservesMetadataSubdirectoriesAndLinks() throws {
        try populate()
        XCTAssertEqual(try run(WallpaperCacheCatalog.script(for: [location]), input: "DELETE\n"), 0)
        XCTAssertEqual(WallpaperCacheCatalog.scan([location]).first?.files, 0)
        for name in ["entries.json", "thumbnail.jpg", "download.mov.part", "nested/keep.mov", "link.mov"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path))
        }
    }
    func testGeneratedAdministratorCommandsHaveValidSyntaxAndNarrowLocations() throws {
        let locations = WallpaperCacheCatalog.locations(home: URL(fileURLWithPath: "/Users/test 'quoted'"))
        XCTAssertEqual(locations.count, 4)
        XCTAssertFalse(locations.contains { $0.path.contains("2K") || $0.path.hasPrefix("/System/") })
        XCTAssertEqual(try run(WallpaperCacheCatalog.script(for: locations), syntax: true), 0)
        XCTAssertEqual(try run(WallpaperCacheCatalog.command(for: locations), syntax: true), 0)
        XCTAssertTrue(WallpaperCacheCatalog.command(for: locations).contains("/usr/bin/sudo"))
    }
}

@MainActor
final class WallpaperCacheViewModelTests: XCTestCase {
    func testSystemResourceCatalogAndReadOnlySnapshot() async throws {
        let location = WallpaperCacheLocation(id: "fixture", name: "Fixture", path: "/fixture", requiresAdministrator: false)
        let model = WallpaperCacheViewModel(fetch: { [.init(location: location, bytes: 1234, allocatedBytes: 4096, files: 2)] })
        await model.refresh()
        XCTAssertEqual(model.bytes, 1234)
        XCTAssertEqual(model.files, 2)
        let catalog = CleanupCommandViewModel()
        catalog.category = .systemResources
        XCTAssertEqual(catalog.rows.map(\.id), ["wallpapers"])
        XCTAssertTrue(try XCTUnwrap(catalog.rows.first).command.contains("DELETE"))
    }
}
