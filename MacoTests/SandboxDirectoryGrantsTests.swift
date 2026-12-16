import XCTest
@testable import Maco

final class SandboxDirectoryGrantsTests: XCTestCase {
    private func data(_ values: [DirectoryLocation]) throws -> Data { try JSONEncoder().encode(values) }
    func testRejectsOversizedPayloadAndTooManyLocations() throws {
        XCTAssertThrowsError(try SandboxDirectoryGrants.decode(Data(repeating: 32, count: SandboxDirectoryGrants.maximumBytes + 1)))
        let values = (0...SandboxDirectoryGrants.maximumLocations).map { DirectoryLocation(path: "/fixture/\($0)", bookmark: Data([1])) }
        XCTAssertThrowsError(try SandboxDirectoryGrants.decode(data(values)))
    }
    func testRejectsMissingBookmarkRelativePathTraversalAndDuplicateLocations() throws {
        for location in [DirectoryLocation(path: "/fixture", bookmark: nil),
                         .init(path: "fixture", bookmark: Data([1])),
                         .init(path: "/fixture/../elsewhere", bookmark: Data([1])),
                         .init(path: "/fixture/\0suffix", bookmark: Data([1]))] {
            XCTAssertThrowsError(try SandboxDirectoryGrants.decode(data([location])))
        }
        let value = DirectoryLocation(path: "/fixture", bookmark: Data([1]))
        XCTAssertThrowsError(try SandboxDirectoryGrants.decode(data([value, value])))
    }
    func testWireRoundTripKeepsExactPathAndBookmark() throws {
        let value = DirectoryLocation(path: "/temporary-fixture", bookmark: Data([1, 2, 3]))
        XCTAssertEqual(try SandboxDirectoryGrants.decode(data([value])), [value])
        XCTAssertEqual(try SandboxDirectoryGrants.decode(Data("[]".utf8)), [])
    }
    func testLegacyLocationsRemainReadableAndReadOnlyGrantsKeepTheirMode() throws {
        let legacy = Data("{\"path\":\"/fixture\",\"bookmark\":\"AQ==\"}".utf8)
        let location = try JSONDecoder().decode(DirectoryLocation.self, from: legacy)
        XCTAssertNil(location.readOnly)
        let readOnly = DirectoryLocation(path: "/fixture", bookmark: Data([1]), readOnly: true)
        XCTAssertEqual(try SandboxDirectoryGrants.decode(data([readOnly])).first?.readOnly, true)
    }
    func testTestHostCannotActivatePersistedProductionGrants() throws {
        XCTAssertThrowsError(try SecurityScopedDirectoryAccess().access(.init(path: "/", bookmark: Data([1]))))
    }
}
