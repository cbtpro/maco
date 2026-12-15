import XCTest
@testable import Maco

@MainActor
final class CleanupCommandTests: XCTestCase {
    func testCategoriesSeparateSharedDownloadsFromProjectBuildArtifacts() throws {
        let model = CleanupCommandViewModel()
        model.category = .packages
        XCTAssertTrue(model.rows.contains { $0.id == "pip" })
        XCTAssertTrue(model.rows.contains { $0.id == "dart" })
        XCTAssertFalse(model.rows.contains { $0.id == "flutter" })
        model.category = .builds
        XCTAssertEqual(Set(model.rows.map(\.id)), ["xcode", "flutter", "maven", "cargo", "go-cache"])
        model.query = "flutter"
        XCTAssertEqual(model.rows.map(\.id), ["flutter"])
        model.category = nil
        XCTAssertTrue(model.rows.contains { $0.id == "dart" })
        XCTAssertEqual(try XCTUnwrap(model.commands.first { $0.id == "flutter" }).command, "flutter clean")
        XCTAssertEqual(try XCTUnwrap(model.commands.first { $0.id == "dart" }).command, "dart pub cache clean")
        model.category = .tools; model.query = ""
        XCTAssertEqual(Set(model.rows.map(\.id)), ["brew", "simulators", "playwright", "cypress"])
    }
    func testLocalDataMethodsNeverDeleteTheLocalTreeOrVirtualDisk() throws {
        let model = CleanupCommandViewModel()
        model.query = ".local"
        XCTAssertTrue(model.rows.contains { $0.id == "podman" })
        XCTAssertTrue(model.rows.contains { $0.id == "uv-python" })
        let podman = try XCTUnwrap(model.commands.first { $0.id == "podman" })
        XCTAssertEqual(podman.command, "podman system df && podman system prune")
        XCTAssertEqual(podman.category, .containers)
        XCTAssertFalse(podman.command.contains("--volumes"))
        XCTAssertFalse(podman.command.contains("--force"))
        let directories = model.commands.filter { $0.category == .applications && $0.id != "uv-python" }
        XCTAssertFalse(directories.isEmpty)
        for row in directories {
            XCTAssertTrue(row.command.hasPrefix("/usr/bin/open '"), row.id)
            XCTAssertFalse(row.command.contains("rm -"), row.id)
        }
        XCTAssertEqual(model.commands.count, Set(model.commands.map(\.id)).count)
    }
    func testPackageCommandsPreserveRuntimeAndEnvironmentManagementBoundaries() throws {
        let commands = Dictionary(uniqueKeysWithValues: CleanupCommandViewModel().commands.map { ($0.id, $0) })
        XCTAssertEqual(commands["conda"]?.command, "conda clean --tarballs")
        XCTAssertEqual(commands["uv-prune"]?.command, "uv cache prune")
        XCTAssertEqual(commands["uv-python"]?.command, "uv python list --only-installed")
        XCTAssertEqual(commands["huggingface"]?.command, "hf cache prune")
        XCTAssertTrue(try XCTUnwrap(commands["maven-dependencies"]).command.contains("-DreResolve=false"))
    }

}
