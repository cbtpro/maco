import XCTest
@testable import Maco

final class CleanupCSVTests: XCTestCase {
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("MacoCSV-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }
    private func fixture() -> Data { CSVDocument.write([CleanupCSVCodec.commandHeaders, ["custom", "packages", "自定义,缓存", "Custom cache", "用户缓存", "User cache", "printf '%s' 'a,b'\nprintf 'done'", "说明", "Description", "提示", "Caution", "https://example.com/docs", "~/.cache/custom", "~/.cache/custom", "Custom Tool"]]) }
    func testCSVHandlesBOMCRLFQuotesUnicodeAndMultilineCommands() throws {
        let rows = [["name", "command", "notes"], ["自定义,缓存", "printf \"ok\"\nnext\r\nlast", ""]]
        XCTAssertEqual(try CSVDocument.read(Data([0xEF,0xBB,0xBF]) + CSVDocument.write(rows)).map(\.fields), rows)
        XCTAssertEqual(try CSVDocument.read(Data("a,b\r\nx,y\r\n\r\n".utf8)).map(\.fields), [["a","b"],["x","y"]])
    }
    func testSyntaxErrorsIncludePhysicalLineAndColumn() throws {
        for value in ["a,b\nx,\"unterminated", "a,b\nx,\"closed\"oops", "a,b\nx,un\"quoted"] {
            XCTAssertThrowsError(try CSVDocument.read(Data(value.utf8))) { error in
                XCTAssertGreaterThanOrEqual((error as? CSVFormatError)?.line ?? 0, 2)
                XCTAssertGreaterThan((error as? CSVFormatError)?.column ?? 0, 0)
            }
        }
        XCTAssertThrowsError(try CSVDocument.read(Data([0xff,0xfe])))
    }
    func testSchemaRejectsDuplicatesUnknownCategoriesColumnsAndUnsafeLinkSchemes() throws {
        let base = try CSVDocument.read(fixture()).map(\.fields)
        for (field, value) in [("category", "unknown"), ("documentation", "javascript:alert(1)"), ("id", "../invalid"), ("command", "{{unknown}}"), ("command", "{{home:../outside}}") ] {
            var rows = base
            rows[1][try XCTUnwrap(rows[0].firstIndex(of: field))] = value
            XCTAssertThrowsError(try CleanupCSVCodec.commands(CSVDocument.write(rows)), field)
        }
        XCTAssertThrowsError(try CleanupCSVCodec.commands(CSVDocument.write(base + [base[1]])))
        XCTAssertThrowsError(try CleanupCSVCodec.commands(Data("id,title\na,b\n".utf8)))
        XCTAssertThrowsError(try CleanupCSVCodec.commands(CSVDocument.write([base[0], Array(base[1].dropLast())])))
        XCTAssertEqual(try CleanupCSVCodec.commands(CSVDocument.write([base[0]])).count, 0)
    }
    func testLegacyColumnsUpgradePreservesCustomRowsAndBacksUpOriginal() throws {
        let defaults = try CleanupCSVCodec.bundled("commands")
        let current = try CSVDocument.read(defaults).map(\.fields)
        let legacy = [Array(current[0].dropLast(3))] + current.dropFirst().map { Array($0.dropLast(3)) }
        var custom = Array(legacy[1]); custom[0] = "my-custom"; custom[6] = "echo 'user custom'"
        let original = CSVDocument.write(legacy + [custom])
        let repository = CleanupCSVRepository(directory: directory, defaults: { _ in defaults })
        try original.write(to: repository.file("commands"))
        let result = try repository.load("commands", decode: CleanupCSVCodec.commands)
        XCTAssertNotNil(result.notice)
        XCTAssertEqual(result.value.count, 38)
        XCTAssertEqual(result.value.last?.command, "echo 'user custom'")
        XCTAssertFalse(try XCTUnwrap(result.value.last?.directories).isEmpty)
        let npm = try XCTUnwrap(result.value.first { $0.id == "npm" })
        XCTAssertTrue(npm.directories.contains(".npm"))
        XCTAssertTrue(npm.programs.contains("Node"))
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory.appendingPathComponent("Backups"), includingPropertiesForKeys: nil).first)
        XCTAssertTrue(backup.lastPathComponent.contains("before-columns"))
        XCTAssertEqual(try Data(contentsOf: backup), original)
        XCTAssertNil(try repository.load("commands", decode: CleanupCSVCodec.commands).notice)
    }
    func testUpgradeBackupFailurePreservesOldSchemaAndModifiedBuiltInDoesNotGetMisleadingPaths() throws {
        let defaults = try CleanupCSVCodec.bundled("commands")
        var legacy = try CSVDocument.read(defaults).map { Array($0.fields.dropLast(3)) }
        legacy[1][6] = "echo altered-target"
        let original = CSVDocument.write(legacy)
        let upgraded = try XCTUnwrap(CleanupCSVCodec.addingImpactColumns(original, defaults: defaults, name: "commands"))
        let values = try CleanupCSVCodec.commands(upgraded)
        XCTAssertEqual(values.first?.command, "echo altered-target")
        XCTAssertTrue(values.first?.programs.contains("Specify programs") == true)
        let repository = CleanupCSVRepository(directory: directory, defaults: { _ in defaults }, backup: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        try original.write(to: repository.file("commands"))
        XCTAssertThrowsError(try repository.load("commands", decode: CleanupCSVCodec.commands))
        XCTAssertEqual(try Data(contentsOf: repository.file("commands")), original)
    }
    func testEveryDefaultHasImpactMetadataAndItIsSearchable() throws {
        let commands = try CleanupCSVCodec.commands(CleanupCSVCodec.bundled("commands"))
        let plans = try CleanupCSVCodec.plans(CleanupCSVCodec.bundled("plans"))
        for value in commands { XCTAssertFalse(value.directories.isEmpty, value.id); XCTAssertFalse(value.programs.isEmpty, value.id) }
        for value in plans { XCTAssertFalse(value.directories.isEmpty, value.id); XCTAssertFalse(value.programs.isEmpty, value.id) }
        XCTAssertTrue(try XCTUnwrap(commands.first { $0.id == "pip" }).matches("Library/Caches/pip"))
        XCTAssertTrue(try XCTUnwrap(commands.first { $0.id == "cocoapods" }).matches("CocoaPods"))
        XCTAssertTrue(try XCTUnwrap(plans.first { $0.id == "device-backups" }).matches("MobileSync"))
        let rows = try CSVDocument.read(CleanupCSVCodec.bundled("plans")).map { Array($0.fields.dropLast(3)) }
        let legacy = CSVDocument.write(rows)
        let repository = CleanupCSVRepository(directory: directory)
        try legacy.write(to: repository.file("plans"))
        XCTAssertEqual(try repository.load("plans", decode: CleanupCSVCodec.plans).value.count, 23)
    }
    func testInitializesMissingFilesAndPreservesUserEditsAcrossLoads() throws {
        let repository = CleanupCSVRepository(directory: directory, defaults: { _ in self.fixture() })
        let initialized = try repository.load("commands", decode: CleanupCSVCodec.commands)
        XCTAssertEqual(initialized.value.first?.id, "custom")
        XCTAssertNil(initialized.notice)
        var rows = try CSVDocument.read(fixture()).map(\.fields)
        rows[1][6] = "echo 'user edit'"
        let edited = CSVDocument.write(rows)
        try edited.write(to: repository.file("commands"))
        XCTAssertEqual(try repository.load("commands", decode: CleanupCSVCodec.commands).value.first?.command, "echo 'user edit'")
        XCTAssertEqual(try Data(contentsOf: repository.file("commands")), edited)
    }
    func testInvalidFileIsBackedUpByteForByteBeforeDefaultRecovery() throws {
        let repository = CleanupCSVRepository(directory: directory, defaults: { _ in self.fixture() })
        let broken = Data("id,category\n\"broken".utf8)
        try broken.write(to: repository.file("commands"))
        let result = try repository.load("commands", decode: CleanupCSVCodec.commands)
        XCTAssertNotNil(result.notice)
        XCTAssertEqual(result.value.first?.id, "custom")
        let backups = try FileManager.default.contentsOfDirectory(at: directory.appendingPathComponent("Backups"), includingPropertiesForKeys: nil)
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups.first)), broken)
        XCTAssertEqual(try Data(contentsOf: repository.file("commands")), fixture())
        XCTAssertNil(try repository.load("commands", decode: CleanupCSVCodec.commands).notice)
    }
    func testFailedBackupNeverOverwritesInvalidFile() throws {
        let repository = CleanupCSVRepository(directory: directory, defaults: { _ in self.fixture() }, backup: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        let broken = Data("not-a-valid-header".utf8)
        try broken.write(to: repository.file("commands"))
        XCTAssertThrowsError(try repository.load("commands", decode: CleanupCSVCodec.commands))
        XCTAssertEqual(try Data(contentsOf: repository.file("commands")), broken)
    }
    func testSymlinkAndOversizedFilesAreNotReinitialized() throws {
        let repository = CleanupCSVRepository(directory: directory, defaults: { _ in self.fixture() })
        let outside = directory.appendingPathComponent("outside.csv")
        let original = Data("keep".utf8); try original.write(to: outside)
        try FileManager.default.createSymbolicLink(at: repository.file("commands"), withDestinationURL: outside)
        XCTAssertThrowsError(try repository.load("commands", decode: CleanupCSVCodec.commands))
        XCTAssertEqual(try Data(contentsOf: outside), original)
        try FileManager.default.removeItem(at: repository.file("commands"))
        let large = Data(repeating: 65, count: 2 * 1024 * 1024 + 1)
        try large.write(to: repository.file("commands"))
        XCTAssertThrowsError(try repository.load("commands", decode: CleanupCSVCodec.commands))
        XCTAssertEqual(try Data(contentsOf: repository.file("commands")), large)
    }
    func testAllPackagedDefaultsAndActionsDecodeWithoutRunningAnything() throws {
        XCTAssertEqual(try CleanupCSVCodec.commands(CleanupCSVCodec.bundled("commands")).count, 37)
        XCTAssertEqual(try CleanupCSVCodec.plans(CleanupCSVCodec.bundled("plans")).count, 23)
        XCTAssertThrowsError(try CleanupCSVCodec.decodeActions("[{\"type\":\"execute\",\"value\":\"rm -rf\"}]"))
        XCTAssertThrowsError(try CleanupCSVCodec.decodeActions("[]"))
        XCTAssertThrowsError(try CleanupCSVCodec.decodeActions("[{\"type\":\"migration\",\"value\":\"unexpected\"}]"))
        XCTAssertEqual(try CleanupCSVCodec.decodeActions("[{\"type\":\"inspect\",\"value\":\"echo custom\"}]"), [.inspect("echo custom")])
    }
}

@MainActor
final class CleanupCSVViewModelTests: XCTestCase {
    func testRecoveryIsReportedAndFailedReloadRetainsLastGoodRows() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MacoCSVVM-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = CleanupCSVRepository(directory: directory)
        let model = CleanupCSVViewModel(repository: repository)
        model.load()
        XCTAssertEqual(model.commands.count, 37)
        XCTAssertEqual(model.plans.count, 23)
        XCTAssertFalse(model.showingMessage)
        try Data("bad".utf8).write(to: repository.file("plans"))
        model.load()
        XCTAssertTrue(model.showingMessage)
        XCTAssertTrue(model.message?.contains("plans.csv") == true)
        try FileManager.default.removeItem(at: repository.file("commands"))
        try FileManager.default.createDirectory(at: repository.file("commands"), withIntermediateDirectories: false)
        model.load()
        XCTAssertEqual(model.commands.count, 37)
        XCTAssertTrue(model.showingMessage)
        model.notifyMissingCommand("missing")
        XCTAssertTrue(model.message?.contains("missing") == true)
    }
}
