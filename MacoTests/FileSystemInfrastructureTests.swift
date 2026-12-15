import Darwin
import Foundation
import XCTest
@testable import Maco

final class FileSystemInfrastructureTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("MacoFileSystem-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { if let root { try FileManager.default.removeItem(at: root) } }
    private func source() throws -> URL {
        let url = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("valuable fixture".utf8).write(to: url.appendingPathComponent("data"))
        return url
    }

    func testSameVolumeMoveKeepsInodeAndContent() throws {
        let source = try source(), destination = root.appendingPathComponent("destination")
        let before = try FileManager.default.attributesOfItem(atPath: source.path)[.systemFileNumber] as? NSNumber
        try LocalDirectoryOperations().moveWithinVolume(from: source, to: destination)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("data")), "valuable fixture")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: destination.path)[.systemFileNumber] as? NSNumber, before)
    }

    func testMoveRejectsOccupiedDirectoryAndDanglingLinkWithoutOverwriting() throws {
        let source = try source(), destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        try Data("keep destination".utf8).write(to: destination.appendingPathComponent("other"))
        XCTAssertThrowsError(try LocalDirectoryOperations().moveWithinVolume(from: source, to: destination))
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("other")), "keep destination")
        let dangling = root.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: root.appendingPathComponent("missing"))
        XCTAssertThrowsError(try LocalDirectoryOperations().moveWithinVolume(from: source, to: dangling))
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("data")), "valuable fixture")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: dangling.path), root.appendingPathComponent("missing").path)
    }

    func testCrossVolumeMoveRefusesBeforeMovingOrCopyingSource() throws {
        let source = try source()
        // /dev is metadata-only here: a unique destination is never created because devices differ.
        let destination = URL(fileURLWithPath: "/dev/MacoFileSystem-" + UUID().uuidString)
        XCTAssertThrowsError(try LocalDirectoryOperations().moveWithinVolume(from: source, to: destination)) { error in
            XCTAssertEqual((error as? POSIXError)?.code, .EXDEV)
        }
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("data")), "valuable fixture")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testLinkOperationsVerifyTargetAndPreserveUnexpectedData() throws {
        let target = try source(), link = root.appendingPathComponent("link")
        try DirectoryLinks.create(at: link, destination: target)
        XCTAssertTrue(DirectoryLinks.matches(link, destination: target))
        XCTAssertThrowsError(try DirectoryLinks.create(at: link, destination: target))
        XCTAssertThrowsError(try DirectoryLinks.remove(at: link, expectedDestination: root.appendingPathComponent("other")))
        XCTAssertTrue(DirectoryLinks.matches(link, destination: target))
        try DirectoryLinks.remove(at: link, expectedDestination: target)
        try FileManager.default.createDirectory(at: link, withIntermediateDirectories: false)
        XCTAssertThrowsError(try DirectoryLinks.remove(at: link, expectedDestination: target))
        XCTAssertTrue(FileManager.default.fileExists(atPath: link.path))
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("data")), "valuable fixture")
    }

    func testVolumeInspectionDoesNotRequireMigrationEligibility() throws {
        let volume = try LocalVolumeInspector().volume(at: root)
        XCTAssertFalse(volume.id.isEmpty)
        XCTAssertGreaterThan(volume.available, 0)
        XCTAssertEqual(volume.fileSystem, try DiskFileSystem.name(at: root))
        let unrelated = DiskVolume(id: "remote", isInternal: false, isLocal: false, isReadOnly: true,
                                   supportsLinks: false, available: 0, fileSystem: "exfat")
        XCTAssertFalse(unrelated.isAppleFormat)
        XCTAssertEqual(DiskFileSystem.title(unrelated.fileSystem), "EXFAT")
    }

    func testExistingBookmarkJSONSchemaSurvivesGenericLocationExtraction() throws {
        let data = Data(#"{"path":"/fixture/cache","bookmark":"AQID"}"#.utf8)
        let value = try JSONDecoder().decode(DirectoryLocation.self, from: data)
        XCTAssertEqual(value.bookmark, Data([1, 2, 3]))
        let legacy = try JSONDecoder().decode(MigrationLocation.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(legacy, value)
        XCTAssertEqual(legacy.url.path, "/fixture/cache")
        XCTAssertThrowsError(try SecurityScopedDirectoryAccess().access(value))
    }

    func testDurabilityRefusesToFollowLinkInsteadOfFlushingUnrelatedFile() throws {
        let source = try source(), link = root.appendingPathComponent("link")
        try DirectoryLinks.create(at: link, destination: source.appendingPathComponent("data"))
        XCTAssertThrowsError(try FileSystemDurability.synchronize(link))
        try FileSystemDurability.synchronize(source.appendingPathComponent("data"))
        try FileSystemDurability.synchronize(source, directory: true)
    }
}
