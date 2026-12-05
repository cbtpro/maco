import Foundation
import XCTest
@testable import Maco

final class TestHostIsolationTests: XCTestCase {
    func testUnitTestsUseIndependentIdentityAndContainer() throws {
        let identifier = try XCTUnwrap(Bundle.main.bundleIdentifier)
        XCTAssertTrue(identifier.hasSuffix(".test-host"), "Unit tests must not launch under the production app identity")
        let group = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "MacoAppGroupIdentifier") as? String)
        XCTAssertTrue(group.hasSuffix(".test-host"))
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes"), "The test host must not register production widget links")
    }
}
