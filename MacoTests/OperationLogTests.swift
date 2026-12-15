import Foundation
import XCTest
@testable import Maco

final class OperationLogReaderTests: XCTestCase {
    private var root: URL!
    private var url: URL { root.appendingPathComponent("migration.log") }
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("MacoLogReader-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    private func line(_ event: String, timestamp: String = "2026-12-06T04:00:00Z", extra: [String: Any] = [:]) throws -> Data {
        var object = extra; object["event"] = event; object["timestamp"] = timestamp
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) + Data([10])
    }
    func testReadsRotationAndKeepsEntryIdentityAcrossRename() throws {
        try line("first").write(to: url)
        let reader = OperationLogReader(url: url)
        let id = try XCTUnwrap(reader.read().entries.first?.id)
        try FileManager.default.moveItem(at: url, to: url.appendingPathExtension("1"))
        try line("second", timestamp: "2026-12-06T04:00:01.123Z").write(to: url)
        let result = try reader.read()
        XCTAssertEqual(result.entries.map(\.event), ["second", "first"])
        XCTAssertEqual(result.entries.last?.id, id)
        XCTAssertEqual(result.entries.last?.source, "migration.log.1")
    }
    func testIgnoresIncompleteFinalWriteAndReadsItAfterCompletion() throws {
        let first = try line("complete")
        let second = try line("next")
        try (first + second.dropLast(3)).write(to: url)
        XCTAssertEqual(try OperationLogReader(url: url).read().entries.map(\.event), ["complete"])
        try (first + second).write(to: url)
        XCTAssertEqual(try OperationLogReader(url: url).read().entries.map(\.event), ["next", "complete"])
    }
    func testBoundedTailDropsUTF8FragmentAndLimitsRowsNewestFirst() throws {
        var data = try line("huge", extra: ["message": String(repeating: "缓存", count: 2000)])
        for index in 0..<6 { data += try line("event-\(index)") }
        try data.write(to: url)
        let result = try OperationLogReader(url: url, maximumBytesPerFile: 256, maximumEntries: 2).read()
        XCTAssertTrue(result.truncated)
        XCTAssertEqual(result.entries.map(\.event), ["event-5", "event-4"])
        XCTAssertFalse(result.entries.contains { $0.event == "unparsed" })
    }
    func testMalformedLinesAndFailureLevelsRemainInspectable() throws {
        let rows = try line("command.failed", extra: ["message": "fixture error"]) +
            line("operation.finished", extra: ["success": false]) + Data("not-json\n".utf8)
        try rows.write(to: url)
        let result = try OperationLogReader(url: url).read()
        XCTAssertEqual(result.entries.filter { $0.level == .error }.count, 2)
        XCTAssertEqual(result.entries.first { $0.event == "unparsed" }?.raw, "not-json")
    }
    func testMissingLogsAreEmptyAndSymbolicLinksAreNotFollowed() throws {
        XCTAssertTrue(try OperationLogReader(url: url).read().entries.isEmpty)
        let other = root.appendingPathComponent("other")
        try line("must-not-read").write(to: other)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: other)
        let result = try OperationLogReader(url: url).read()
        XCTAssertTrue(result.entries.isEmpty)
        XCTAssertFalse(result.issues.isEmpty)
    }
}

@MainActor
final class OperationLogViewModelTests: XCTestCase {
    func testRefreshFilteringAndSelectionKeepStableIdentity() async throws {
        let entries = [
            OperationLogEntry(id: "1", timestamp: Date(), event: "cache_cleanup.command.failed", level: .error, summary: "failed", raw: "cache nvm failed", source: "fixture", pid: 1),
            OperationLogEntry(id: "2", timestamp: Date(), event: "capacity.completed", level: .info, summary: "done", raw: "capacity npm", source: "fixture", pid: 1)
        ]
        let model = OperationLogViewModel(reader: FixtureOperationLogReader(entries: entries))
        await model.refresh()
        XCTAssertEqual(model.entries.count, 2)
        model.level = .error
        XCTAssertEqual(model.rows.map(\.id), ["1"])
        XCTAssertEqual(model.selectedID, "1")
        await model.refresh()
        XCTAssertEqual(model.selectedID, "1")
        model.query = "npm"
        XCTAssertTrue(model.rows.isEmpty)
        model.resetFilters()
        model.event = "capacity.completed"
        XCTAssertEqual(model.rows.map(\.id), ["2"])
    }
}

private struct FixtureOperationLogReader: OperationLogReading {
    let entries: [OperationLogEntry]
    func read() throws -> OperationLogSnapshot { .init(entries: entries) }
}
