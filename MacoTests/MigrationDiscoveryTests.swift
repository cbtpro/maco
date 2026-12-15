import Darwin
import Foundation
import Security
import XCTest
@testable import Maco

final class MigrationDiscoveryTests: XCTestCase {
    private var root: URL!
    private var home: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MacoCatalog-" + UUID().uuidString)
        home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    private func directory(_ path: String) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private let apps = [
        MigrationDiscoveredApp(name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", path: "/Applications/Xcode.app"),
        MigrationDiscoveredApp(name: "Android Studio", bundleIdentifier: "com.google.android.studio", path: "/Applications/Android Studio.app"),
        MigrationDiscoveredApp(name: "Docker", bundleIdentifier: "com.docker.docker", path: "/Applications/Docker.app")
    ]

    @MainActor
    func testAncestorAuthorizationDerivesExactChildBookmarkAndReusesIt() throws {
        let suite = "MacoRootAccess-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let ancestor = MigrationLocation(path: "/Volumes/Work", bookmark: Data([1]))
        defaults.set(try JSONEncoder().encode([ancestor.path: ancestor]), forKey: "migration_authorized_directories")
        var opened: [String] = []; var releases = 0; var derived = 0
        let store = MigrationAuthorizationStore(defaults: defaults, access: { location in
            opened.append(location.path); return { releases += 1 }
        }, makeLocation: { url in derived += 1; return .init(path: url.path, bookmark: Data([2])) })
        let child = URL(fileURLWithPath: "/Volumes/Work/data/cache", isDirectory: true)
        XCTAssertEqual(store.existing(child)?.path, child.path)
        XCTAssertEqual(store.existing(child)?.path, child.path)
        XCTAssertEqual(opened, [ancestor.path, child.path])
        XCTAssertEqual(derived, 1)
        XCTAssertEqual(releases, 2)
        XCTAssertNil(store.existing(URL(fileURLWithPath: "/Volumes/Work-Other/data")))
    }

    @MainActor
    func testDiskAuthorizationUsesVolumeBoundaryAndDoesNotMatchSiblingPrefixes() {
        XCTAssertEqual(MigrationAuthorizationStore.volumeRoot(for: URL(fileURLWithPath: "/Users/test/.npm")).path, "/")
        XCTAssertEqual(MigrationAuthorizationStore.volumeRoot(for: URL(fileURLWithPath: "/Volumes/External Disk/data")).path, "/Volumes/External Disk")
        XCTAssertTrue(MigrationAuthorizationStore.covers("/", path: "/Users/test"))
        XCTAssertFalse(MigrationAuthorizationStore.covers("/Volumes/Work", path: "/Volumes/Work2/cache"))
    }

    func testIdleSDKAdbDoesNotBlockAVDRestoreButRealUseRemainsChecked() {
        let source = "/Users/test/.android/avd"
        let adb = "/Volumes/External/sdk/platform-tools/adb"
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .androidAVD, applicationPath: "/Applications/Android Studio.app", sourcePath: source,
            processLines: "501 " + adb, userID: 501), [])
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .androidSDK, applicationPath: "/Applications/Android Studio.app", sourcePath: "/Volumes/External/sdk",
            processLines: "501 " + adb, userID: 501), ["adb"])
        XCTAssertTrue(MigrationProcessPolicy.requiresOpenFileInspection(profile: .androidAVD, executable: adb))
        XCTAssertEqual(MigrationProcessPolicy.workingDirectoryBlocker(executable: adb, directory: source + "/Pixel.avd", sourcePath: source, originalPath: nil), "cwd:adb")
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .androidAVD, applicationPath: "", sourcePath: source,
            processLines: "501 " + source + "/adb", userID: 501), ["adb"])
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .androidAVD, applicationPath: "", sourcePath: source,
            processLines: "501 /sdk/emulator/qemu-system-aarch64", userID: 501), ["qemu-system-aarch64"])
    }

    func testDiscoversSDKAVDXcodeAndDockerWithoutManualPaths() throws {
        for path in ["Library/Android/sdk/platform-tools", ".android/avd", "Library/Developer/Xcode/DerivedData",
                     "Library/Developer/Xcode/Archives", "Library/Developer/Xcode/iOS DeviceSupport"] { _ = try directory(path) }
        let docker = try directory("Library/Containers/com.docker.docker/Data/vms/0/data")
        try Data(repeating: 1, count: 1024).write(to: docker.appendingPathComponent("Docker.raw"))
        let candidates = MigrationCatalog.discover(applications: apps, home: home, environment: [:], estimateBudget: 1)
        XCTAssertEqual(Set(candidates.map(\.profile)), Set([.developerData, .androidUserData, .androidData, .androidSDK, .androidAVD, .xcodeData, .xcodeDerivedData, .xcodeArchives, .xcodeDeviceSupport, .dockerDesktop]))
        XCTAssertEqual(Set(candidates.map(\.id)).count, candidates.count)
        XCTAssertTrue(candidates.allSatisfy { !$0.sourcePath.isEmpty })
    }

    func testShellPathResolutionNeverExecutesCommandsOrLeaksOtherVariables() throws {
        let script = """
        export OUT_DEV="/Volumes/External Disk/dev"
        export ANDROID_HOME="$OUT_DEV/Android/sdk"
        export PRIVATE_TOKEN="do-not-return"
        export ANDROID_AVD_HOME="$(touch /tmp/maco-should-never-run)"
        export CYCLE="$CYCLE"
        export ANDROID_SDK_ROOT="$CYCLE"
        """
        try Data(script.utf8).write(to: home.appendingPathComponent(".zshrc"))
        let hints = MigrationCatalog.shellAndroidHints(home: home)
        XCTAssertEqual(hints, ["ANDROID_HOME": "/Volumes/External Disk/dev/Android/sdk"])
        XCTAssertNil(hints["PRIVATE_TOKEN"])
    }

    func testNvmConfiguredRootRetainsSpecializedLinkPolicyWithoutAllowingArbitraryParents() throws {
        let nvm = try directory(".nvm")
        XCTAssertTrue(MigrationCatalog.permits(.nvmVersions, bundleIdentifier: "io.nvm", source: nvm, home: home, environment: [:]))
        XCTAssertFalse(MigrationCatalog.permits(.nvmVersions, bundleIdentifier: "io.nvm", source: home, home: home, environment: [:]))
        XCTAssertFalse(MigrationCatalog.permits(.nvmVersions, bundleIdentifier: "wrong", source: nvm, home: home, environment: [:]))
        XCTAssertTrue(MigrationProfile.nvmVersions.preservesToolLinks)
    }

    func testProcessConflictFindsOwningApplicationFromParentsWithoutArguments() throws {
        let owner = MigrationProcessConflict.owner(pid: 35, executable: "/Users/test/.nvm/bin/node") { pid in
            pid == 35 ? (19, "/Applications/DeepSeek Harness.app/Contents/MacOS/DeepSeek Harness") : nil
        }
        XCTAssertEqual(owner, "DeepSeek Harness")
        XCTAssertNil(MigrationProcessConflict.owner(pid: 35, executable: "/fixture/node", parent: { _ in (35, "/fixture/node") }))
        let conflict = MigrationProcessConflict(pid: 35, process: "node", executable: "/fixture/node", application: owner, reason: "程序位于迁移目录内")
        XCTAssertEqual(try JSONDecoder().decode(MigrationProcessConflict.self, from: JSONEncoder().encode(conflict)), conflict)
        XCTAssertTrue(conflict.summary.contains("DeepSeek Harness"))
        XCTAssertTrue(conflict.summary.contains("node"))
        XCTAssertTrue(conflict.summary.contains("35"))
    }

    func testCustomXcodePathsAndSDKEnvironmentAreDiscovered() throws {
        _ = try directory("Library/Preferences")
        let custom = try directory("BuildCache")
        let values = ["IDECustomDerivedDataLocation": custom.path]
        try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
            .write(to: home.appendingPathComponent("Library/Preferences/com.apple.dt.Xcode.plist"))
        XCTAssertEqual(MigrationCatalog.sourcePaths(for: .xcodeDerivedData, home: home, environment: [:]).map(\.path), [custom.path])
        let sdk = try directory("custom-sdk")
        let candidates = MigrationCatalog.discover(applications: [], home: home, environment: ["ANDROID_HOME": sdk.path])
        XCTAssertEqual(candidates.first?.profile, .androidSDK)
        XCTAssertEqual(candidates.first?.application.path, "")
        XCTAssertEqual(candidates.first?.sourcePath, sdk.path)
    }

    @MainActor
    func testAndroidRootGroupsSDKButKeepsAVDAndIndependentSDKSeparate() async throws {
        let sdk = try directory("Library/Android/sdk/platform-tools").deletingLastPathComponent()
        let root = sdk.deletingLastPathComponent()
        _ = try directory("Library/Android/other-data")
        let avd = try directory(".android/avd")
        let custom = try directory("custom-sdk")
        let candidates = MigrationCatalog.discover(applications: [], home: home,
            environment: ["ANDROID_HOME": custom.path], estimateBudget: 0)
        XCTAssertTrue(candidates.contains { $0.profile == .androidData && $0.sourcePath == root.path })
        XCTAssertTrue(MigrationCatalog.permits(.androidData, bundleIdentifier: "com.google.android.studio", source: root, home: home, environment: [:]))
        XCTAssertFalse(MigrationCatalog.permits(.androidData, bundleIdentifier: "com.google.android.studio", source: root.deletingLastPathComponent(), home: home, environment: [:]))
        XCTAssertTrue(MigrationCatalog.permits(.androidSDK, bundleIdentifier: "com.google.android.studio", source: sdk, home: home, environment: [:]))
        let model = StorageMigrationViewModel(discovery: VSCodeProjectFixture(candidates: candidates))
        model.scan()
        for _ in 0..<100 where model.isScanning { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(Set(model.migrationCandidates.map(\.sourcePath)), Set([root.path, avd.deletingLastPathComponent().path, custom.path]))
        XCTAssertTrue(MigrationProfile.androidData.preservesToolLinks)
        XCTAssertNil(MigrationProfile.androidData.rebuildableCachePaths)
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .androidData, applicationPath: "", sourcePath: root.path,
            processLines: "501 " + sdk.appendingPathComponent("platform-tools/adb").path, userID: 501), ["adb"])
    }

    @MainActor
    func testAndroidUserRootIncludesAVDAndKeepsIndependentAVDCompatible() async throws {
        let avd = try directory(".android/avd")
        let root = avd.deletingLastPathComponent()
        try Data("fixture key".utf8).write(to: root.appendingPathComponent("adbkey"))
        let custom = try directory("custom-avd")
        let candidates = MigrationCatalog.discover(applications: [], home: home,
            environment: ["ANDROID_AVD_HOME": custom.path], estimateBudget: 0)
        XCTAssertTrue(candidates.contains { $0.profile == .androidUserData && $0.sourcePath == root.path })
        XCTAssertTrue(MigrationCatalog.permits(.androidUserData, bundleIdentifier: "com.google.android.studio", source: root, home: home, environment: [:]))
        XCTAssertFalse(MigrationCatalog.permits(.androidUserData, bundleIdentifier: "com.google.android.studio", source: home, home: home, environment: [:]))
        XCTAssertTrue(MigrationCatalog.permits(.androidAVD, bundleIdentifier: "com.google.android.studio", source: avd, home: home, environment: [:]))
        let model = StorageMigrationViewModel(discovery: VSCodeProjectFixture(candidates: candidates))
        model.scan()
        for _ in 0..<100 where model.isScanning { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(Set(model.migrationCandidates.map(\.sourcePath)), Set([root.path, custom.path]))
        let configured = try directory("custom-android/avd").deletingLastPathComponent()
        XCTAssertEqual(MigrationCatalog.sourcePaths(for: .androidUserData, home: home,
            environment: ["ANDROID_USER_HOME": configured.path]).map(\.path), [configured.path])
        XCTAssertTrue(MigrationProfile.androidUserData.preservesToolLinks)
        XCTAssertNil(MigrationProfile.androidUserData.rebuildableCachePaths)
        // Unlike an AVD-only move, the parent contains keys used by even an idle ADB server.
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .androidUserData, applicationPath: "", sourcePath: root.path,
            processLines: "501 /sdk/platform-tools/adb", userID: 501), ["adb"])
    }

    @MainActor
    func testDeveloperRootGroupsXcodeAndCoreSimulatorWithLegacyCompatibility() async throws {
        let xcode = try directory("Library/Developer/Xcode/DerivedData").deletingLastPathComponent()
        let root = xcode.deletingLastPathComponent()
        _ = try directory("Library/Developer/CoreSimulator/Devices")
        let custom = try directory("custom-builds")
        let prefs = try directory("Library/Preferences").appendingPathComponent("com.apple.dt.Xcode.plist")
        try PropertyListSerialization.data(fromPropertyList: ["IDECustomDerivedDataLocation": custom.path], format: .binary, options: 0).write(to: prefs)
        let candidates = MigrationCatalog.discover(applications: apps, home: home, environment: [:], estimateBudget: 0)
        XCTAssertTrue(candidates.contains { $0.profile == .developerData && $0.sourcePath == root.path })
        XCTAssertTrue(MigrationCatalog.permits(.developerData, bundleIdentifier: "com.apple.dt.Xcode", source: root, home: home, environment: [:]))
        XCTAssertFalse(MigrationCatalog.permits(.developerData, bundleIdentifier: "com.apple.dt.Xcode", source: root.deletingLastPathComponent(), home: home, environment: [:]))
        XCTAssertTrue(MigrationCatalog.permits(.xcodeData, bundleIdentifier: "com.apple.dt.Xcode", source: xcode, home: home, environment: [:]))
        let model = StorageMigrationViewModel(discovery: VSCodeProjectFixture(candidates: candidates))
        model.scan()
        for _ in 0..<100 where model.isScanning { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(Set(model.migrationCandidates.map(\.sourcePath)), Set([root.path, custom.path]))
        XCTAssertTrue(MigrationProfile.developerData.preservesToolLinks)
        XCTAssertNil(MigrationProfile.developerData.rebuildableCachePaths)
        XCTAssertTrue(MigrationProcessPolicy.requiresOpenFileInspection(profile: .developerData, executable: "/usr/libexec/CoreSimulatorService"))
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .developerData, applicationPath: "", sourcePath: root.path,
            processLines: "501 /tools/Simulator\n501 /tools/launchd_sim\n501 " + root.appendingPathComponent("Other/tool").path,
            userID: 501), ["Simulator", "launchd_sim", "tool"])
    }

    func testLocationOnlyDiscoveryReturnsStatesWithoutEnumeratingCapacity() throws {
        _ = try directory("Library/Android/sdk/platform-tools")
        let candidates = MigrationCatalog.discover(applications: [], home: home, environment: [:], estimateBudget: 0)
        let sdk = try XCTUnwrap(candidates.first { $0.profile == .androidSDK })
        XCTAssertEqual(sdk.state, .ready)
        XCTAssertNil(sdk.estimatedBytes)
        XCTAssertTrue(sdk.estimateIsPartial)
    }

    func testHarmonyDiscoveryOffersWholeHuaweiDirectoryWithoutDuplicateSDKChildren() throws {
        let huawei = try directory("Library/Huawei")
        _ = try directory("Library/Huawei/Sdk/system-image")
        _ = try directory("Library/Huawei/other-development-data")
        let app = MigrationDiscoveredApp(name: "DevEco Studio", bundleIdentifier: "com.huawei.devecostudio.ds", path: "/Applications/DevEco-Studio.app")
        let candidates = MigrationCatalog.discover(applications: [app], home: home,
            environment: ["HOS_SDK_HOME": huawei.appendingPathComponent("Sdk").path])
            .filter { $0.profile == .harmonySDK }
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates.first?.sourcePath, huawei.path)
        XCTAssertEqual(candidates.first?.application, app)
        XCTAssertTrue(MigrationCatalog.permits(.harmonySDK, bundleIdentifier: app.bundleIdentifier, source: huawei, home: home))
        XCTAssertFalse(MigrationCatalog.permits(.harmonySDK, bundleIdentifier: app.bundleIdentifier, source: huawei.appendingPathComponent("Sdk"), home: home))
        XCTAssertNil(MigrationProfile.harmonySDK.rebuildableCachePaths)
        XCTAssertTrue(MigrationProfile.harmonySDK.preservesToolLinks)
    }

    func testHarmonyFindsIndependentOpenHarmonyAndLiteralEnvironmentWithoutIDE() throws {
        let sdk = try directory("Library/OpenHarmony/Sdk")
        let custom = try directory("custom-harmony-sdk")
        try Data("export HOS_SDK_HOME=\"$HOME/custom-harmony-sdk\"\nexport OHOS_SDK_HOME=\"$(touch /tmp/maco-never-run)\"\n".utf8)
            .write(to: home.appendingPathComponent(".zshrc"))
        let candidates = MigrationCatalog.discover(applications: [], home: home, environment: [:]).filter { $0.profile == .harmonySDK }
        XCTAssertEqual(Set(candidates.map(\.sourcePath)), Set([sdk.path, custom.path]))
        XCTAssertTrue(candidates.allSatisfy { $0.application.path.isEmpty })
        XCTAssertNil(MigrationCatalog.shellMigrationHints(home: home)["OHOS_SDK_HOME"])
    }

    func testHarmonyNeverOffersAppEmbeddedSDKIncludingSymlinkHints() throws {
        let embedded = try directory("DevEco.app/Contents/sdk/default")
        let alias = home.appendingPathComponent("sdk-alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: embedded)
        let paths = MigrationCatalog.sourcePaths(for: .harmonySDK, home: home,
            environment: ["HOS_SDK_HOME": embedded.path, "OHOS_SDK_HOME": alias.path])
        XCTAssertFalse(paths.contains(embedded))
        XCTAssertFalse(paths.contains(alias))
    }

    func testHarmonyParentLinkAndDisconnectedDiskRemainRecognizable() throws {
        _ = try directory("Library")
        let source = home.appendingPathComponent("Library/Huawei")
        let external = root.appendingPathComponent("external-huawei")
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: source, withDestinationURL: external)
        let linked = try XCTUnwrap(MigrationCatalog.discover(applications: [], home: home, environment: [:]).first { $0.profile == .harmonySDK })
        XCTAssertEqual(linked.resolvedDataPath, external.path)
        XCTAssertNotEqual(linked.state, .ready)
        try FileManager.default.removeItem(at: external)
        let offline = try XCTUnwrap(MigrationCatalog.discover(applications: [], home: home, environment: [:]).first { $0.profile == .harmonySDK })
        XCTAssertEqual(offline.state, .unavailable)
    }

    func testHarmonyProcessPolicyBlocksDevelopmentToolsButNotUnrelatedNodeOrJava() {
        let source = "/Users/test/Library/Huawei"
        let lines = "501 /fixture/node\n501 /fixture/java\n501 /fixture/hdc\n501 /fixture/hvigorw\n501 /fixture/ohpm\n501 /fixture/qemu-system-aarch64\n501 \(source)/Sdk/bin/tool\n501 /Applications/DevEco-Studio.app/Contents/MacOS/deveco"
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .harmonySDK,
            applicationPath: "/Applications/DevEco-Studio.app", sourcePath: source, processLines: lines, userID: 501),
            ["deveco", "hdc", "hvigorw", "ohpm", "qemu-system-aarch64", "tool"])
        XCTAssertTrue(MigrationProcessPolicy.requiresOpenFileInspection(profile: .harmonySDK, executable: "/fixture/node"))
        XCTAssertTrue(MigrationProcessPolicy.requiresOpenFileInspection(profile: .harmonySDK, executable: "/fixture/java"))
        XCTAssertEqual(MigrationProcessPolicy.workingDirectoryBlocker(executable: "/fixture/java",
            directory: source + "/Sdk", sourcePath: source, originalPath: nil), "cwd:java")
    }

    func testExistingDockerImageLinkIsNotOfferedAsAnInternalMigration() throws {
        let data = try directory("Library/Containers/com.docker.docker/Data/vms/0/data")
        let elsewhere = try directory("elsewhere")
        let image = elsewhere.appendingPathComponent("Docker.raw")
        try Data(repeating: 0, count: 1024).write(to: image)
        try FileManager.default.createSymbolicLink(at: data.appendingPathComponent("Docker.raw"), withDestinationURL: image)
        let candidate = try XCTUnwrap(MigrationCatalog.discover(applications: apps, home: home, environment: [:]).first { $0.profile == .dockerDesktop })
        XCTAssertNotEqual(candidate.state, .ready)
        XCTAssertEqual(candidate.resolvedDataPath, image.resolvingSymlinksInPath().path)
    }

    func testDisconnectedDockerImageLinkIsUnavailableRatherThanOfferedForMigration() throws {
        let data = try directory("Library/Containers/com.docker.docker/Data/vms/0/data")
        try FileManager.default.createSymbolicLink(atPath: data.appendingPathComponent("Docker.raw").path, withDestinationPath: root.appendingPathComponent("offline-volume/Docker.raw").path)
        let candidate = try XCTUnwrap(MigrationCatalog.discover(applications: apps, home: home, environment: [:]).first { $0.profile == .dockerDesktop })
        XCTAssertEqual(candidate.state, .unavailable)
    }

    func testDeveloperToolsAreDiscoveredWithoutManuallyChoosingApplications() throws {
        for path in [".npm/_cacache", ".nvm/.cache", ".nvm/versions/node/v22/bin", ".vscode/extensions"] {
            _ = try directory(path)
        }
        let code = MigrationDiscoveredApp(name: "Visual Studio Code", bundleIdentifier: "com.microsoft.VSCode", path: "/Applications/Visual Studio Code.app")
        let candidates = MigrationCatalog.discover(applications: [code], home: home, environment: [:])
        XCTAssertEqual(Set(candidates.map(\.profile)), Set([.npmCache, .nvmCache, .nvmVersions, .vscodeExtensions, .vscodeData]))
        XCTAssertTrue(candidates.filter { ![.vscodeExtensions, .vscodeData].contains($0.profile) }.allSatisfy { $0.application.path.isEmpty })
        XCTAssertEqual(candidates.first { $0.profile == .vscodeExtensions }?.application.path, code.path)
    }

    @MainActor
    func testVSCodeRootIsOneProjectWhileLegacyAndCustomExtensionLocationsStayValid() async throws {
        let extensions = try directory(".vscode/extensions")
        let root = try directory(".vscode/agent-plugins").deletingLastPathComponent()
        let app = MigrationDiscoveredApp(name: "VS Code", bundleIdentifier: "com.microsoft.VSCode", path: "/Applications/Visual Studio Code.app")
        let candidates = MigrationCatalog.discover(applications: [app], home: home, environment: [:], estimateBudget: 0)
        XCTAssertTrue(candidates.contains { $0.profile == .vscodeData && $0.sourcePath == root.path })
        XCTAssertTrue(MigrationCatalog.permits(.vscodeData, bundleIdentifier: app.bundleIdentifier, source: root, home: home, environment: [:]))
        XCTAssertFalse(MigrationCatalog.permits(.vscodeData, bundleIdentifier: app.bundleIdentifier, source: home, home: home, environment: [:]))
        XCTAssertTrue(MigrationCatalog.permits(.vscodeExtensions, bundleIdentifier: app.bundleIdentifier, source: extensions, home: home, environment: [:]))
        let model = StorageMigrationViewModel(discovery: VSCodeProjectFixture(candidates: candidates))
        model.scan()
        for _ in 0..<100 where model.isScanning { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(model.migrationCandidates.filter { [.vscodeData, .vscodeExtensions].contains($0.profile) }.map(\.sourcePath), [root.path])
        let custom = try directory("custom-extensions")
        let overridden = MigrationCatalog.discover(applications: [app], home: home, environment: ["VSCODE_EXTENSIONS": custom.path], estimateBudget: 0)
        XCTAssertTrue(overridden.contains { $0.profile == .vscodeData && $0.sourcePath == root.path })
        XCTAssertTrue(overridden.contains { $0.profile == .vscodeExtensions && $0.sourcePath == custom.path })
    }

    func testCustomDeveloperPathsUseEnvironmentAndReadOnlyConfiguration() throws {
        _ = try directory("node-cache")
        _ = try directory("node-manager/.cache")
        _ = try directory("node-manager/versions")
        _ = try directory("code-extensions")
        try Data("export TOOLS=\"$HOME\"\nexport NVM_DIR=\"$TOOLS/node-manager\"\nexport VSCODE_EXTENSIONS=\"$TOOLS/code-extensions\"\n".utf8).write(to: home.appendingPathComponent(".zshrc"))
        try Data("//registry.example/:_authToken=never-return-this\ncache=${HOME}/node-cache\n".utf8).write(to: home.appendingPathComponent(".npmrc"))
        XCTAssertEqual(MigrationCatalog.sourcePaths(for: .npmCache, home: home, environment: [:]).map(\.path), [home.appendingPathComponent("node-cache").path])
        XCTAssertEqual(MigrationCatalog.sourcePaths(for: .nvmCache, home: home, environment: [:]).map(\.path), [home.appendingPathComponent("node-manager/.cache").path])
        XCTAssertEqual(MigrationCatalog.sourcePaths(for: .nvmVersions, home: home, environment: [:]).map(\.path), [home.appendingPathComponent("node-manager/versions").path])
        XCTAssertEqual(MigrationCatalog.sourcePaths(for: .vscodeExtensions, home: home, environment: [:]).map(\.path), [home.appendingPathComponent("code-extensions").path])
        let override = home.appendingPathComponent("override").path
        XCTAssertEqual(MigrationCatalog.sourcePaths(for: .npmCache, home: home, environment: ["npm_config_cache": override]).map(\.path), [override])
        XCTAssertEqual(MigrationCatalog.sourcePaths(for: .nvmCache, home: home, environment: ["NVM_DIR": override]).map(\.path), [override + "/.cache"])
        XCTAssertEqual(MigrationCatalog.sourcePaths(for: .nvmVersions, home: home, environment: ["NVM_DIR": "$(touch /tmp/never-run)"]).count, 0)
    }

    func testDeviceSupportAllowsUnrelatedDeviceConsoleButRetainsDebuggersAndPathChecks() {
        let cache = "/Users/test/Library/Developer/Xcode/iOS DeviceSupport"
        let console = "501 /Library/Developer/PrivateFrameworks/CoreDevice.framework/Resources/bin/devicectl"
        XCTAssertTrue(MigrationProcessPolicy.blockers(profile: .xcodeDeviceSupport, applicationPath: "/Applications/Xcode.app", sourcePath: cache, processLines: console, userID: 501).isEmpty)
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .xcodeArchives, applicationPath: "/Applications/Xcode.app", sourcePath: "/Archives", processLines: console, userID: 501), ["devicectl"])
        let active = "501 /fixture/debugserver\n501 " + cache + "/bin/devicectl"
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .xcodeDeviceSupport, applicationPath: "", sourcePath: cache, processLines: active, userID: 501), ["debugserver", "devicectl"])
        XCTAssertEqual(MigrationProcessPolicy.workingDirectoryBlocker(executable: "/fixture/devicectl", directory: cache + "/Symbols", sourcePath: cache, originalPath: nil), "cwd:devicectl")
    }

    func testApplicationProcessCheckRejectsExitedEntriesAndUnrelatedReusedPIDs() throws {
        var path = [CChar](repeating: 0, count: 4096)
        XCTAssertGreaterThan(proc_pidpath(getpid(), &path, UInt32(path.count)), 0)
        let imageDirectory = URL(fileURLWithPath: String(cString: path)).deletingLastPathComponent().path
        XCTAssertTrue(MigrationProcessPolicy.isLiveApplicationProcess(getpid(), applicationPath: imageDirectory))
        XCTAssertFalse(MigrationProcessPolicy.isLiveApplicationProcess(getpid(), applicationPath: "/fixture/Xcode.app"))
        XCTAssertFalse(MigrationProcessPolicy.isLiveApplicationProcess(-1, applicationPath: imageDirectory))
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try child.run(); child.waitUntilExit()
        XCTAssertFalse(MigrationProcessPolicy.isLiveApplicationProcess(child.processIdentifier, applicationPath: "/usr"))
    }

    func testXcodeSigningRequirementCompilesAndRejectsOtherAppleAppsAndUnsignedPaths() throws {
        var requirement: SecRequirement?
        XCTAssertEqual(SecRequirementCreateWithString(MigrationApplicationSignature.xcodeRequirement as CFString, [], &requirement), errSecSuccess)
        XCTAssertNotNil(requirement)
        XCTAssertFalse(MigrationApplicationSignature.isTrustedXcode(at: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")))
        let unsigned = try directory("Xcode.app")
        XCTAssertFalse(MigrationApplicationSignature.isTrustedXcode(at: unsigned))
    }

    func testNvmDownloadOperationsAllowUnrelatedNodeButVersionMigrationStillBlocksIt() {
        let lines = "501 /Users/test/.nvm/versions/node/v24/bin/node"
        let cache = "/Users/test/.nvm/.cache"
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .nvmCache, applicationPath: "", sourcePath: cache,
            processLines: lines, userID: 501, forCacheCleanup: true), [])
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .nvmCache, applicationPath: "", sourcePath: cache,
            processLines: lines, userID: 501), [])
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .nvmVersions, applicationPath: "", sourcePath: "/Users/test/.nvm/versions",
            processLines: lines, userID: 501, forCacheCleanup: true), ["node"])
        let writers = "501 /usr/bin/curl\n501 /usr/bin/tar\n501 /Users/test/.nvm/.cache/bin/node"
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .nvmCache, applicationPath: "", sourcePath: cache,
            processLines: writers, userID: 501, forCacheCleanup: true), ["curl", "node", "tar"])
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .nvmCache, applicationPath: "", sourcePath: cache,
            processLines: writers, userID: 501), ["curl", "node", "tar"])
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .nvmCache, applicationPath: "", sourcePath: cache,
            processLines: "501 /Users/test/.workbuddy/binaries/node/versions/22/bin/node\n501 /usr/local/bin/node", userID: 501), [])
        XCTAssertEqual(MigrationProcessPolicy.workingDirectoryBlocker(executable: "/bin/zsh", directory: cache + "/src",
            sourcePath: cache, originalPath: nil), "cwd:zsh")
    }

    func testOpenFileInspectionFindsActualCacheUseAndDoesNotMatchSiblingDirectories() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent(".cache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let file = cache.appendingPathComponent("archive")
        try Data("fixture".utf8).write(to: file)
        let handle = try FileHandle(forReadingFrom: file)
        XCTAssertEqual(try MigrationOpenFileInspector.blocker(pid: getpid(), executable: "/fixture/node", sourcePath: cache.path), "file:node")
        XCTAssertEqual(try MigrationOpenFileInspector.blocker(pid: getpid(), executable: "/fixture/devicectl", sourcePath: cache.path), "file:devicectl")
        XCTAssertEqual(try MigrationOpenFileInspector.blocker(pid: getpid(), executable: "/fixture/adb", sourcePath: cache.path), "file:adb")
        XCTAssertNil(try MigrationOpenFileInspector.blocker(pid: getpid(), executable: "/fixture/node", sourcePath: cache.path + "-other"))
        // After switching the source to a symlink, open descriptors can still refer to the retained original.
        let original = root.appendingPathComponent(".maco-original-" + UUID().uuidString)
        try FileManager.default.moveItem(at: cache, to: original)
        let target = root.appendingPathComponent("external")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: cache, withDestinationURL: target)
        XCTAssertEqual(try MigrationOpenFileInspector.blocker(pid: getpid(), executable: "/fixture/node", sourcePath: cache.path, originalPath: original.path), "file:node")
        try handle.close()
        XCTAssertNil(try MigrationOpenFileInspector.blocker(pid: getpid(), executable: "/fixture/node", sourcePath: cache.path, originalPath: original.path))
    }

    func testNpmCacheAllowsUnrelatedNodeAndRetainsActualCacheInspection() {
        let source = "/Users/test/.npm"
        let lines = "501 /Users/test/.nvm/versions/node/v22/bin/node\n501 /Users/test/.workbuddy/binaries/node/bin/node\n501 /usr/local/bin/nodejs"
        for cleanup in [false, true] {
            XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .npmCache, applicationPath: "", sourcePath: source,
                processLines: lines, userID: 501, forCacheCleanup: cleanup), [])
        }
        XCTAssertTrue(MigrationProcessPolicy.requiresOpenFileInspection(profile: .npmCache, executable: "/usr/local/bin/node"))
        XCTAssertTrue(MigrationProcessPolicy.requiresOpenFileInspection(profile: .npmCache, executable: "/usr/local/bin/nodejs"))
        XCTAssertTrue(MigrationProcessPolicy.requiresOpenFileInspection(profile: .nvmCache, executable: "/usr/local/bin/node"))
        XCTAssertTrue(MigrationProcessPolicy.requiresOpenFileInspection(profile: .xcodeDeviceSupport, executable: "/fixture/devicectl"))
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .npmCache, applicationPath: "", sourcePath: source,
            processLines: "501 \(source)/_npx/tool/bin/node\n501 /usr/local/bin/npm\n501 /usr/local/bin/pnpm", userID: 501), ["node", "npm", "pnpm"])
        XCTAssertEqual(MigrationProcessPolicy.workingDirectoryBlocker(executable: "/usr/local/bin/node", directory: source + "/_cacache",
            sourcePath: source, originalPath: nil), "cwd:node")
    }

    func testPackageManagerTitlesRemainBlockedWithoutExposingArguments() {
        for name in ["npm", "npx", "yarn", "pnpm", "corepack"] {
            XCTAssertEqual(MigrationProcessPolicy.packageManagerTitleBlocker(name + " install private-value"), name)
            XCTAssertEqual(MigrationProcessPolicy.packageManagerTitleBlocker("/usr/local/bin/" + name), name)
        }
        for title in ["node", "/usr/local/bin/node", "npm-server", "", "my-npm-task"] {
            XCTAssertNil(MigrationProcessPolicy.packageManagerTitleBlocker(title))
        }
    }
    func testUnrelatedNodeNamesNeverBlockAnyMigrationProfile() {
        for profile in MigrationProfile.allCases {
            for cleanup in [false, true] {
                XCTAssertEqual(MigrationProcessPolicy.blockers(profile: profile, applicationPath: "/fixture/App.app", sourcePath: "/fixture/data",
                    processLines: "501 /usr/local/bin/node\n501 /opt/homebrew/bin/nodejs\n501 /Users/test/.nvm/versions/node/v22/bin/node", userID: 501, forCacheCleanup: cleanup), [])
            }
            XCTAssertTrue(MigrationProcessPolicy.requiresOpenFileInspection(profile: profile, executable: "/usr/local/bin/node"))
            XCTAssertEqual(MigrationProcessPolicy.blockers(profile: profile, applicationPath: "/fixture/App.app", sourcePath: "/fixture/data",
                processLines: "501 /fixture/data/tool/node\n501 /fixture/App.app/Contents/MacOS/nodejs", userID: 501), ["node", "nodejs"])
        }
    }

    func testDeveloperProcessChecksBlockJobsWithoutKillingOrBlockingIdleShells() {
        let lines = """
          501 /Users/test/.nvm/versions/node/v22/bin/node
          501 /usr/bin/curl
          501 /Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)
          501 /Users/test/.vscode/extensions/vendor/tool/server
          501 /bin/zsh
          502 /usr/local/bin/npm
        """
        for profile: MigrationProfile in [.npmCache, .nvmCache, .nvmVersions] {
            let blockers = MigrationProcessPolicy.blockers(profile: profile, applicationPath: "", sourcePath: "/Users/test/.nvm/versions", processLines: lines, userID: 501)
            XCTAssertTrue(blockers.contains("node"))
            XCTAssertFalse(blockers.contains("zsh"))
            XCTAssertFalse(blockers.contains("npm"))
        }
        XCTAssertTrue(MigrationProcessPolicy.blockers(profile: .nvmCache, applicationPath: "", sourcePath: "/Users/test/.nvm/.cache", processLines: lines, userID: 501).contains("curl"))
        let code = MigrationProcessPolicy.blockers(profile: .vscodeExtensions, applicationPath: "/Applications/Visual Studio Code.app", sourcePath: "/Users/test/.vscode/extensions", processLines: lines, userID: 501)
        XCTAssertTrue(code.contains("Code Helper (Plugin)"))
        XCTAssertTrue(code.contains("server"))
    }

    func testTerminalWorkingDirectoriesAreCheckedBeforeAndAfterPathSwitch() {
        let source = "/Users/test/.nvm/versions"
        let original = "/Users/test/.nvm/.maco-original-" + UUID().uuidString
        XCTAssertEqual(MigrationProcessPolicy.workingDirectoryBlocker(executable: "/bin/zsh", directory: source + "/node/v22", sourcePath: source, originalPath: original), "cwd:zsh")
        XCTAssertEqual(MigrationProcessPolicy.workingDirectoryBlocker(executable: "/bin/zsh", directory: original + "/node/v22", sourcePath: source, originalPath: original), "cwd:zsh")
        XCTAssertNil(MigrationProcessPolicy.workingDirectoryBlocker(executable: "/bin/zsh", directory: "/Users/test/projects", sourcePath: source, originalPath: original))
        XCTAssertNil(MigrationProcessPolicy.workingDirectoryBlocker(executable: "/bin/zsh", directory: source + "-other", sourcePath: source, originalPath: original))
    }

    @MainActor
    func testUserCacheGroupsHuggingFaceAndRetainsIndependentCacheLocations() async throws {
        let hf = try directory(".cache/huggingface")
        let root = hf.deletingLastPathComponent()
        _ = try directory(".cache/pip")
        let custom = try directory("custom-hf")
        let candidates = MigrationCatalog.discover(applications: [], home: home,
            environment: ["HF_HOME": custom.path], estimateBudget: 0)
        XCTAssertTrue(candidates.contains { $0.profile == .userCache && $0.sourcePath == root.path })
        XCTAssertTrue(MigrationCatalog.permits(.userCache, bundleIdentifier: MigrationProfile.userCache.bundleIdentifier!, source: root, home: home, environment: [:]))
        XCTAssertFalse(MigrationCatalog.permits(.userCache, bundleIdentifier: MigrationProfile.userCache.bundleIdentifier!, source: home, home: home, environment: [:]))
        XCTAssertTrue(MigrationCatalog.permits(.huggingFaceCache, bundleIdentifier: "co.huggingface.cache", source: hf, home: home, environment: [:]))
        let model = StorageMigrationViewModel(discovery: VSCodeProjectFixture(candidates: candidates))
        model.scan()
        for _ in 0..<100 where model.isScanning { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(Set(model.migrationCandidates.map(\.sourcePath)), Set([root.path, custom.path]))
        let xdg = try directory("xdg-cache")
        XCTAssertEqual(Set(MigrationCatalog.sourcePaths(for: .userCache, home: home, environment: ["XDG_CACHE_HOME": xdg.path]).map(\.path)), Set([root.path, xdg.path]))
        XCTAssertTrue(MigrationProcessPolicy.requiresOpenFileInspection(profile: .userCache, executable: "/Applications/Other.app/Contents/MacOS/Other"))
        XCTAssertTrue(MigrationProfile.userCache.preservesToolLinks)
        XCTAssertNil(MigrationProfile.userCache.rebuildableCachePaths)
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .userCache, applicationPath: "", sourcePath: root.path,
            processLines: "501 /tools/python3.12", userID: 501), ["python3.12"])
    }

    func testHuggingFaceCacheIsDiscoveredWithoutAnInstalledAIApp() throws {
        let cache = try directory(".cache/huggingface/hub")
        let candidates = MigrationCatalog.discover(applications: [], home: home, environment: [:])
        let candidate = try XCTUnwrap(candidates.first { $0.profile == .huggingFaceCache })
        XCTAssertEqual(candidate.sourcePath, cache.deletingLastPathComponent().path)
        XCTAssertEqual(candidate.application.path, "")
        XCTAssertEqual(candidate.state, .ready)
        XCTAssertTrue(candidate.profile.isCommandLineTool)
    }

    func testBlockedConfigurationReadDoesNotBlockOtherPathsOrCreateDuplicateReaders() {
        let reader = MigrationConfigurationReader()
        let release = DispatchSemaphore(value: 0)
        let entered = expectation(description: "blocked reader entered once")
        entered.assertForOverFulfill = true
        let start = Date()
        XCTAssertNil(reader.read("blocked", timeout: 0.02) { entered.fulfill(); release.wait(); return nil })
        XCTAssertNil(reader.read("blocked", timeout: 0.02) { XCTFail("duplicate reader"); return nil })
        XCTAssertEqual(reader.read("readable") { Data("path hint".utf8) }, Data("path hint".utf8))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        release.signal()
        wait(for: [entered], timeout: 1)
    }

    func testHuggingFaceCustomCachesAreDiscoveredWithoutOverlappingTransactions() throws {
        try Data("export HF_HOME=\"$HOME/ai-cache\"\nexport HF_HUB_CACHE=\"$HF_HOME/hub\"\nexport HF_DATASETS_CACHE=\"$HOME/datasets\"\nexport HF_TOKEN=\"private-token\"\n".utf8).write(to: home.appendingPathComponent(".zshrc"))
        let paths = MigrationCatalog.sourcePaths(for: .huggingFaceCache, home: home, environment: [:]).map(\.path)
        XCTAssertEqual(Set(paths), Set([home.appendingPathComponent(".cache/huggingface").path, home.appendingPathComponent("ai-cache").path, home.appendingPathComponent("datasets").path]))
        XCTAssertNil(MigrationCatalog.shellMigrationHints(home: home)["HF_TOKEN"])
        let xdg = MigrationCatalog.sourcePaths(for: .huggingFaceCache, home: home, environment: ["HF_HOME": "$(invalid)", "XDG_CACHE_HOME": home.appendingPathComponent("xdg").path])
        XCTAssertFalse(xdg.contains { $0.path.contains("$(") })
    }

    func testHuggingFaceXDGCacheAndOfflineLinks() throws {
        let xdg = try directory("xdg/huggingface")
        XCTAssertTrue(MigrationCatalog.sourcePaths(for: .huggingFaceCache, home: home, environment: ["XDG_CACHE_HOME": home.appendingPathComponent("xdg").path]).map(\.path).contains(xdg.path))
        _ = try directory(".cache")
        try FileManager.default.createSymbolicLink(atPath: home.appendingPathComponent(".cache/huggingface").path, withDestinationPath: root.appendingPathComponent("offline/huggingface").path)
        XCTAssertEqual(MigrationCatalog.discover(applications: [], home: home, environment: [:]).first { $0.profile == .huggingFaceCache }?.state, .unavailable)
    }

    func testHuggingFaceBlocksAIConsumersButNotUnrelatedEditorsOrOtherUsers() {
        let lines = """
        501 /env/bin/python3.12
        501 /env/bin/hf
        501 /env/bin/hf-xet
        501 /env/bin/jupyter-lab
        501 /Applications/LM Studio.app/Contents/MacOS/LM Studio
        501 /Users/test/.lmstudio/bin/llmster
        501 /Applications/Visual Studio Code.app/Contents/MacOS/Electron
        502 /other/bin/python
        501 /bin/zsh
        """
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .huggingFaceCache, applicationPath: "", sourcePath: "/Users/test/.cache/huggingface", processLines: lines, userID: 501), ["LM Studio", "hf", "hf-xet", "jupyter-lab", "llmster", "python3.12"])
    }

    func testOldRequestsDecodeAsAdvancedGenericWithoutLosingBookmarks() throws {
        let request = MigrationRequest(application: .init(name: "Test", bundleIdentifier: "example", path: "/Test.app"),
                                       sourceParent: .init(path: "/source", bookmark: Data([1, 2])), directoryName: "data",
                                       targetRoot: .init(path: "/target", bookmark: Data([3, 4])), profile: .androidAVD)
        let data = try JSONEncoder().encode(request)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "profile")
        let legacy = try JSONDecoder().decode(MigrationRequest.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(legacy.profile, .generic)
        XCTAssertEqual(legacy.sourceParent.bookmark, Data([1, 2]))
        XCTAssertEqual(try JSONDecoder().decode(MigrationRequest.self, from: data).profile, .androidAVD)
    }

    func testProcessPolicyFindsOnlyRelevantUserJobsAndHandlesSpaces() {
        let lines = """
          501 /Applications/Android Studio.app/Contents/jbr/bin/java
          501 /Users/test/Library/Android/sdk/platform-tools/adb
          502 /Users/other/Library/Android/sdk/emulator/emulator
          501 /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild
          501 /Applications/Docker.app/Contents/MacOS/com.docker.backend
          501 /bin/zsh
        """
        let android = MigrationProcessPolicy.blockers(profile: .androidSDK, applicationPath: "/Applications/Android Studio.app",
                                                      sourcePath: "/Users/test/Library/Android/sdk", processLines: lines, userID: 501)
        XCTAssertEqual(android, ["adb", "java"])
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .xcodeArchives, applicationPath: "/Applications/Xcode.app", sourcePath: "/Archives", processLines: lines, userID: 501), ["xcodebuild"])
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .dockerDesktop, applicationPath: "/Applications/Docker.app", sourcePath: "/Docker", processLines: lines, userID: 501), ["com.docker.backend"])
        XCTAssertEqual(MigrationProcessPolicy.blockers(profile: .generic, applicationPath: "/Applications/Docker.app", sourcePath: "/Docker", processLines: lines, userID: 501), ["com.docker.backend"])
        XCTAssertTrue(MigrationProcessPolicy.blockers(profile: .generic, applicationPath: "/Applications/Other.app", sourcePath: "/Other", processLines: lines, userID: 501).isEmpty)
    }
}

@MainActor
final class MigrationAutomaticFlowTests: XCTestCase {
    func testProjectParentsHideChildMigrationRowsButKeepCacheCleanup() async {
        func item(_ profile: MigrationProfile, path: String) -> MigrationCandidate {
            .init(profile: profile, application: .init(name: profile.titleKey, bundleIdentifier: profile.bundleIdentifier!, path: ""),
                sourcePath: path, resolvedDataPath: path, state: .ready, estimatedBytes: 1, estimateIsPartial: false)
        }
        let nvm = item(.nvmVersions, path: "/Users/test/.nvm")
        let cache = item(.nvmCache, path: "/Users/test/.nvm/.cache")
        let xcode = item(.xcodeData, path: "/Users/test/Library/Developer/Xcode")
        let derived = item(.xcodeDerivedData, path: xcode.sourcePath + "/DerivedData")
        let support = item(.xcodeDeviceSupport, path: xcode.sourcePath + "/iOS DeviceSupport")
        let model = makeModel(FixtureMigrationDiscovery(candidates: [nvm, cache, xcode, derived, support]))
        model.scan(); await waitForScan(model)
        XCTAssertEqual(Set(model.candidateRows.map(\.id)), Set([nvm.id, xcode.id]))
        XCTAssertEqual(Set(model.cleanableCandidateRows.map(\.id)), Set([cache.id, derived.id]))
    }
    private func outcome(_ candidate: MigrationCandidate, phase: MigrationRecord.Phase) -> MigrationRecord {
        let source = URL(fileURLWithPath: candidate.sourcePath)
        let request = MigrationRequest(application: .init(name: candidate.application.name,
            bundleIdentifier: candidate.application.bundleIdentifier, path: candidate.application.path),
            sourceParent: .init(path: source.deletingLastPathComponent().path, bookmark: nil),
            directoryName: source.lastPathComponent, targetRoot: .init(path: "/Volumes/External", bookmark: nil), profile: candidate.profile)
        return .init(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: phase)
    }

    func testCompletedOutcomeImmediatelyChangesRowWithoutWaitingForDiscoveryAndKeepsOtherSelections() async throws {
        let item = candidate(.xcodeDerivedData), other = candidate(.nvmVersions)
        let discovery = FixtureMigrationDiscovery(candidates: [item, other])
        let model = makeModel(discovery)
        model.scan(); await waitForScan(model)
        model.setCandidateTableSelection([item.id, other.id])
        let record = outcome(item, phase: .completed)
        model.applyCandidateOutcome(record)
        XCTAssertEqual(discovery.calls, 1)
        let updated = try XCTUnwrap(model.candidates.first { $0.id == item.id })
        XCTAssertEqual(updated.state, .external)
        XCTAssertEqual(updated.resolvedDataPath, record.destination.path)
        XCTAssertFalse(MigrationCandidateRowViewModel(updated).canMigrate)
        XCTAssertEqual(model.selectedCandidateIDs, [other.id])
        XCTAssertEqual(model.candidates.first { $0.id == other.id }, other)
        model.applyCandidateOutcome(record)
        XCTAssertEqual(model.candidates.first { $0.id == item.id }, updated)
        model.applyCandidateOutcome(outcome(item, phase: .restored))
        XCTAssertEqual(model.candidates.first { $0.id == item.id }?.state, .ready)
        XCTAssertEqual(model.candidates.first { $0.id == item.id }?.resolvedDataPath, item.sourcePath)
    }

    func testUnverifiedAndVendorOutcomesNeverClaimDataMoved() async {
        let item = candidate(.xcodeDerivedData), docker = candidate(.dockerDesktop)
        let model = makeModel(FixtureMigrationDiscovery(candidates: [item, docker]))
        model.scan(); await waitForScan(model)
        for phase: MigrationRecord.Phase in [.copying, .switching, .verifying, .recoveryRequired] {
            model.applyCandidateOutcome(outcome(item, phase: phase))
            XCTAssertEqual(model.candidates.first { $0.id == item.id }, item)
        }
        model.applyCandidateOutcome(outcome(docker, phase: .vendorBackupReady))
        model.applyCandidateOutcome(outcome(docker, phase: .completed))
        XCTAssertEqual(model.candidates.first { $0.id == docker.id }, docker)
        let wrong = outcome(candidate(.npmCache), phase: .completed)
        model.applyCandidateOutcome(wrong)
        XCTAssertEqual(model.candidates.first { $0.id == item.id }, item)
    }
    private func candidate(_ profile: MigrationProfile, state: MigrationCandidate.State = .ready, bytes: Int64? = 1024, partial: Bool = false) -> MigrationCandidate {
        .init(profile: profile, application: .init(name: profile.titleKey, bundleIdentifier: profile.bundleIdentifier!, path: ""),
              sourcePath: "/Users/fixture/" + profile.rawValue, resolvedDataPath: state == .external ? "/Volumes/External/" + profile.rawValue : "/Users/fixture/" + profile.rawValue,
              state: state, estimatedBytes: bytes, estimateIsPartial: partial)
    }
    private func makeModel(_ discovery: FixtureMigrationDiscovery) -> StorageMigrationViewModel {
        StorageMigrationViewModel(discovery: discovery, discoverDisks: { [.init(id: "external", name: "External", path: "/Volumes/Test", available: 1_000_000, fileSystem: "apfs")] })
    }
    private func waitForScan(_ model: StorageMigrationViewModel) async {
        for _ in 0..<100 { if !model.isScanning { return }; await Task.yield() }
        XCTFail("Fixture discovery did not finish")
    }

    func testCleanupRowsIgnoreMigrationSearchAndExcludeNonDisposableData() async {
        let model = makeModel(FixtureMigrationDiscovery(candidates: [candidate(.npmCache), candidate(.nvmCache),
            candidate(.xcodeDerivedData), candidate(.nvmVersions), candidate(.huggingFaceCache), candidate(.npmCache, state: .external)]))
        model.scan(); await waitForScan(model)
        model.candidateQuery = "nothing-matches"
        XCTAssertTrue(model.candidateRows.isEmpty)
        XCTAssertEqual(Set(model.cleanableCandidateRows.map(\.id)), Set([candidate(.npmCache).id, candidate(.nvmCache).id, candidate(.xcodeDerivedData).id]))
    }

    func testMultiSelectionSurvivesSearchAndOnlyReadyRowsCanMigrate() async {
        let first = candidate(.npmCache), second = candidate(.nvmCache), external = candidate(.huggingFaceCache, state: .external)
        let model = makeModel(FixtureMigrationDiscovery(candidates: [first, second, external]))
        model.scan(); await waitForScan(model)
        model.setCandidateTableSelection([first.id, second.id, external.id])
        XCTAssertEqual(Set(model.selectedCandidates.map(\.id)), [first.id, second.id])
        XCTAssertTrue(model.canPrepare)
        model.candidateQuery = first.sourcePath
        model.setCandidateTableSelection([])
        XCTAssertEqual(model.selectedCandidateIDs, [second.id, external.id])
        model.candidateQuery = ""
        model.setCandidateTableSelection([external.id])
        XCTAssertFalse(model.canPrepare)
    }

    func testCapacityProgressDoesNotReplaceFullCachedValueWithPartialSize() {
        let item = candidate(.npmCache, bytes: 100, partial: true)
        let partial = MigrationCandidateRowViewModel(item, capacity: .init(bytes: 9000, files: 30, phase: "统计中"))
        XCTAssertTrue(partial.capacityText.hasPrefix("≥ "))
        XCTAssertEqual(partial.capacitySortValue, -1)
        let cached = MigrationCapacitySnapshot(path: item.resolvedDataPath, bytes: 34000000000, files: 100, date: Date())
        let refreshing = MigrationCandidateRowViewModel(item, capacity: .init(snapshot: cached, bytes: 9000, phase: "统计中"))
        XCTAssertEqual(refreshing.capacitySortValue, cached.bytes)
        XCTAssertFalse(refreshing.capacityText.hasPrefix("≥ "))
        let moved = candidate(.npmCache, state: .external, bytes: 100, partial: true)
        XCTAssertEqual(MigrationCandidateRowViewModel(moved, capacity: .init(snapshot: cached)).capacitySortValue, -1)
    }

    func testCapacityCachePersistsOnlyCompletedSnapshots() throws {
        let suite = "MacoCapacityTest-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = MigrationCapacityCache(defaults: defaults)
        let snapshot = MigrationCapacitySnapshot(path: "/fixture", bytes: 12345, files: 2, date: Date())
        cache.save(["complete": .init(snapshot: snapshot), "partial": .init(bytes: 999)])
        XCTAssertEqual(cache.load(), ["complete": snapshot])
    }

    func testBackgroundCapacityPublishesPartialThenFullAndCachesIt() async throws {
        let item = candidate(.npmCache, bytes: 10, partial: true)
        let reader = FixtureCapacityReader()
        let suite = "MacoCapacityProgress-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = MigrationCapacityCache(defaults: defaults)
        let model = StorageMigrationViewModel(discovery: FixtureMigrationDiscovery(candidates: [item]), capacityReader: reader, capacityCache: cache)
        defer { model.setCapacityVisible(false) }
        model.scan(); await waitForScan(model)
        for _ in 0..<100 { if model.capacityStates[item.id]?.bytes == 1234 { break }; await Task.yield() }
        XCTAssertEqual(model.capacityStates[item.id]?.bytes, 1234)
        XCTAssertTrue(try XCTUnwrap(model.candidateRows.first).capacityText.hasPrefix("≥ "))
        reader.finish()
        for _ in 0..<100 { if model.capacityStates[item.id]?.snapshot != nil { break }; await Task.yield() }
        XCTAssertEqual(model.candidateRows.first?.capacitySortValue, 5678)
        XCTAssertEqual(cache.load()[item.id]?.bytes, 5678)
    }

    func testCopiedCleanupCommandsPinAndQuotePathsAndRejectInstalledData() throws {
        let npm = candidate(.npmCache)
        let weird = MigrationCandidate(profile: npm.profile, application: npm.application,
            sourcePath: "/fixture/a'b $(touch nope)", resolvedDataPath: "/fixture/a'b $(touch nope)", state: .ready, estimatedBytes: nil, estimateIsPartial: true)
        let command = try XCTUnwrap(MigrationCleanupCommand.script(for: weird))
        XCTAssertTrue(command.contains("maco_cache=$1"))
        XCTAssertTrue(command.contains("'\"'\"'"))
        XCTAssertTrue(command.contains("cache clean --force"))
        XCTAssertNil(MigrationCleanupCommand.script(for: candidate(.nvmVersions)))
        XCTAssertNil(MigrationCleanupCommand.script(for: candidate(.npmCache, state: .external)))
    }

    func testTableInspectionCannotPrepareOrCleanExternalAndUnavailableRows() async {
        let ready = candidate(.npmCache), external = candidate(.huggingFaceCache, state: .external), missing = candidate(.androidSDK, state: .unavailable)
        let model = makeModel(FixtureMigrationDiscovery(candidates: [ready, external, missing]))
        model.scan(); await waitForScan(model)
        model.focusCandidate(ready.id)
        XCTAssertTrue(model.canPrepare)
        model.requestCacheCleanup(ready.id)
        XCTAssertEqual(model.pendingCacheCleanup?.id, ready.id)
        model.cancelCacheCleanup()
        XCTAssertEqual(model.selectedCandidate?.id, ready.id)
        model.focusCandidate(external.id)
        XCTAssertEqual(model.focusedCandidateRow?.id, external.id)
        XCTAssertEqual(model.focusedCandidateRow?.resolvedPath, external.resolvedDataPath)
        XCTAssertNil(model.selectedCandidate)
        XCTAssertNil(model.sourceParent)
        XCTAssertFalse(model.canPrepare)
        model.requestCacheCleanup(external.id)
        XCTAssertNil(model.pendingCacheCleanup)
        model.focusCandidate(missing.id)
        XCTAssertFalse(model.focusedCandidateRow?.canMigrate ?? true)
        XCTAssertFalse(model.canPrepare)
    }

    func testTableSortingAndFilteringPreserveSelectionByIdentityAndIgnorePartialSizes() async {
        let small = candidate(.npmCache, bytes: 100), large = candidate(.nvmCache, bytes: 10000), partial = candidate(.xcodeDerivedData, bytes: 99999, partial: true)
        let model = makeModel(FixtureMigrationDiscovery(candidates: [small, partial, large]))
        model.scan(); await waitForScan(model)
        model.focusCandidate(large.id)
        model.candidateSortOrder = [KeyPathComparator(\MigrationCandidateRowViewModel.capacitySortValue, order: .reverse)]
        XCTAssertEqual(model.candidateRows.map(\.id), [large.id, small.id, partial.id])
        XCTAssertEqual(model.candidateRows.last?.capacitySortValue, -1)
        model.candidateQuery = small.sourcePath
        XCTAssertEqual(model.candidateRows.map(\.id), [small.id])
        XCTAssertNil(model.candidateTableSelectionID)
        model.focusCandidate(nil) // Native table deselects a filtered-out row.
        XCTAssertEqual(model.selectedCandidate?.id, large.id)
        model.candidateQuery = ""
        XCTAssertEqual(model.candidateTableSelectionID, large.id)
        model.focusCandidate(nil)
        XCTAssertFalse(model.canPrepare)
    }

    func testTableLocksSelectionDuringScanAndRejectsStaleCleanupConfirmation() async {
        let ready = candidate(.npmCache), other = candidate(.nvmCache)
        let discovery = FixtureMigrationDiscovery(candidates: [ready, other])
        let model = makeModel(discovery)
        model.scan(); await waitForScan(model)
        model.focusCandidate(ready.id)
        model.requestCacheCleanup(ready.id)
        discovery.candidates = [candidate(.npmCache, state: .external), other]
        model.scan()
        model.focusCandidate(other.id)
        XCTAssertEqual(model.selectedCandidate?.id, ready.id)
        await waitForScan(model)
        XCTAssertNil(model.selectedCandidate)
        model.confirmCacheCleanup()
        XCTAssertNil(model.pendingCacheCleanup)
        XCTAssertFalse(model.isBusy)
        XCTAssertFalse(model.canPrepare)
    }

    func testInspectedExternalRowCanBeSelectedWhenRescanFindsItInternalAgain() async {
        let external = candidate(.npmCache, state: .external)
        let discovery = FixtureMigrationDiscovery(candidates: [external])
        let model = makeModel(discovery)
        model.scan(); await waitForScan(model)
        model.focusCandidate(external.id)
        XCTAssertNil(model.selectedCandidate)
        discovery.candidates = [candidate(.npmCache)]
        model.scan(); await waitForScan(model)
        model.focusCandidate(external.id)
        XCTAssertEqual(model.selectedCandidate?.id, external.id)
        XCTAssertTrue(model.canPrepare)
    }

    func testDefaultIsAutomaticAndSelectionPopulatesPathsWhileAdvancedClearsThem() async {
        let candidate = MigrationCandidate(profile: .androidAVD, application: .init(name: "Android Studio", bundleIdentifier: "com.google.android.studio", path: "/Applications/Android Studio.app"),
                                           sourcePath: "/Users/test/.android/avd", resolvedDataPath: "/Users/test/.android/avd", state: .ready, estimatedBytes: 1234, estimateIsPartial: false)
        let discovery = FixtureMigrationDiscovery(candidates: [candidate])
        let model = StorageMigrationViewModel(discovery: discovery, discoverDisks: { [.init(id: "external", name: "External", path: "/Volumes/Test", available: 1_000_000, fileSystem: "apfs")] })
        XCTAssertFalse(model.advanced)
        model.scanIfNeeded()
        for _ in 0..<100 { if !model.isScanning { break }; await Task.yield() }
        XCTAssertEqual(model.candidates, [candidate])
        XCTAssertEqual(model.selectedDiskID, "external")
        model.select(candidate)
        XCTAssertEqual(model.directoryName, "avd")
        XCTAssertEqual(model.sourceParent?.path, "/Users/test/.android")
        XCTAssertTrue(model.canPrepare)
        model.scanIfNeeded()
        XCTAssertEqual(discovery.calls, 1)
        model.advanced = true
        XCTAssertNil(model.selectedCandidate)
        XCTAssertNil(model.sourceParent)
        XCTAssertFalse(model.canPrepare)
    }
}

@MainActor
private final class FixtureMigrationDiscovery: MigrationDiscovering {
    var candidates: [MigrationCandidate]
    var calls = 0
    init(candidates: [MigrationCandidate]) { self.candidates = candidates }
    func scan() async throws -> [MigrationCandidate] { calls += 1; return candidates }
}

@MainActor
final class MigrationCustomDirectoryTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var domain: String!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        domain = "MacoCustomDirectoryTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: domain)!
    }
    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: domain)
        try FileManager.default.removeItem(at: root)
    }
    private func store() -> MigrationCustomItemStore {
        let base = root.path + "/"
        return MigrationCustomItemStore(defaults: defaults, allowed: { $0.path.hasPrefix(base) })
    }
    private var parent: MigrationLocation { .init(path: root.path, bookmark: Data([1])) }
    private func folder(_ name: String) throws -> URL {
        let path = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }
    func testCustomItemsPersistAndDetectLocationWithoutCapacityInput() throws {
        let path = try folder("models with spaces")
        try store().save(name: "模型数据", source: path, parent: parent, replacing: nil)
        let rows = try store().merge([], access: { _ in {} })
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.title, "模型数据")
        XCTAssertEqual(row.sourcePath, path.path)
        XCTAssertNotEqual(row.state, .unavailable)
        XCTAssertNil(row.estimatedBytes)
        XCTAssertEqual(row.authorizedParent, parent)
        XCTAssertEqual(try store().load().count, 1)
        XCTAssertTrue(MigrationProfile.generic.allowsMissingApplication)
        XCTAssertEqual(MigrationCandidateRowViewModel(row).name, "模型数据")
    }

    func testEditingNvmToConfiguredRootUsesNvmAdapterAndRemainsEditable() throws {
        let nvm = try folder(".nvm")
        try store().save(name: "My nvm", source: nvm, parent: parent, replacing: nil)
        let row = try XCTUnwrap(store().merge([], home: root, environment: [:], access: { _ in {} }).first)
        XCTAssertEqual(row.profile, .nvmVersions)
        XCTAssertEqual(row.application.bundleIdentifier, "io.nvm")
        XCTAssertEqual(row.title, "My nvm")
        try store().save(name: "Renamed", source: nvm, parent: parent, replacing: row)
        XCTAssertEqual(try store().load().count, 1)
        try store().remove(row)
        XCTAssertTrue(try store().load().isEmpty)
    }
    func testEditingAutomaticEntryMasksOriginalAndRemovalRestoresItWithoutTouchingFiles() throws {
        let original = try folder("original"), custom = try folder("custom"), changed = try folder("changed")
        let automatic = MigrationCandidate(profile: .npmCache, application: .init(name: "npm", bundleIdentifier: "org.npmjs.npm", path: ""),
            sourcePath: original.path, resolvedDataPath: original.path, state: .ready, estimatedBytes: 123, estimateIsPartial: false)
        try store().save(name: "自定义 npm", source: custom, parent: parent, replacing: automatic)
        let first = try XCTUnwrap(store().merge([automatic], access: { _ in {} }).first)
        XCTAssertEqual(first.sourcePath, custom.path)
        try store().save(name: "修改后的名称", source: changed, parent: parent, replacing: first)
        let rows = try store().merge([automatic], access: { _ in {} })
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.sourcePath, changed.path)
        XCTAssertEqual(try store().load().first?.replacesID, automatic.id)
        try store().remove(XCTUnwrap(rows.first))
        XCTAssertEqual(try store().merge([automatic], access: { _ in {} }), [automatic])
        for path in [original, custom, changed] { XCTAssertTrue(FileManager.default.fileExists(atPath: path.path)) }
    }
    func testInvalidDuplicateAndMismatchedParentCannotOverwriteSavedItems() throws {
        let path = try folder("data")
        try store().save(name: "Data", source: path, parent: parent, replacing: nil)
        XCTAssertThrowsError(try store().save(name: "Duplicate", source: path, parent: parent, replacing: nil))
        XCTAssertThrowsError(try store().validate(name: "", path: path.path))
        XCTAssertThrowsError(try store().validate(name: "Data", path: "relative/path"))
        XCTAssertThrowsError(try store().validate(name: "Data", path: root.path))
        XCTAssertThrowsError(try store().validate(name: "Data", path: root.appendingPathComponent("App.app/data").path))
        XCTAssertThrowsError(try store().save(name: "Wrong", source: root.appendingPathComponent("new"), parent: .init(path: "/wrong", bookmark: nil), replacing: nil))
        XCTAssertEqual(try store().load().map(\.name), ["Data"])
    }
    func testLostAccessAndDisconnectedLinksRemainVisibleAsUnavailable() throws {
        let path = root.appendingPathComponent("data")
        try FileManager.default.createSymbolicLink(atPath: path.path, withDestinationPath: root.appendingPathComponent("offline/data").path)
        try store().save(name: "Data", source: path, parent: parent, replacing: nil)
        XCTAssertEqual(try store().merge([], access: { _ in {} }).first?.state, .unavailable)
        XCTAssertEqual(try store().merge([], access: { _ in throw POSIXError(.EACCES) }).first?.state, .unavailable)
        XCTAssertEqual(try store().load().count, 1)
    }
}

@MainActor
private final class FixtureCapacityReader: MigrationCapacityReading {
    private var continuation: CheckedContinuation<Void, Never>?
    func finish() { continuation?.resume(); continuation = nil }
    func measure(_ candidate: MigrationCandidate, cancellation: MigrationCancellation,
                 progress: @escaping (Int64, Int) -> Void, waiting: @escaping (Bool) -> Void) async throws -> MigrationCapacitySnapshot {
        await withCheckedContinuation { value in continuation = value; progress(1234, 2) }
        try cancellation.check()
        return .init(path: candidate.resolvedDataPath, bytes: 5678, files: 4, date: Date())
    }
}


@MainActor
private struct VSCodeProjectFixture: MigrationDiscovering {
    let candidates: [MigrationCandidate]
    func scan() async throws -> [MigrationCandidate] { candidates }
}

@MainActor
final class MigrationProjectPolicyTests: XCTestCase {
    private var defaults: UserDefaults!
    private var domain: String!
    private var home: URL!
    override func setUpWithError() throws {
        domain = "MacoPolicyTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: domain)!
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: domain)
        try FileManager.default.removeItem(at: home)
    }
    private func store() -> MigrationProjectPolicyStore {
        let root = home.path + "/"
        return MigrationProjectPolicyStore(defaults: defaults, home: home, allowed: { $0.path.hasPrefix(root) })
    }
    private func data(_ policy: MigrationProjectPolicy) throws -> Data { try JSONEncoder().encode(policy) }
    func testExportUsesPortableHomeAndNeverSharesBookmarksOrHistory() throws {
        let path = home.appendingPathComponent("models").path
        let item = MigrationCustomItem(id: UUID(), name: "Models", sourcePath: path,
            parent: .init(path: home.path, bookmark: Data("PRIVATE-BOOKMARK".utf8)), replacesID: nil)
        defaults.set(try JSONEncoder().encode([item]), forKey: "migration_custom_items_v1")
        let output = try store().exportData()
        let text = String(decoding: output, as: UTF8.self)
        XCTAssertTrue(text.contains("~/models"))
        XCTAssertFalse(text.contains(home.path))
        XCTAssertFalse(text.contains("bookmark"))
        XCTAssertFalse(text.contains("parent"))
        let loaded = try JSONDecoder().decode(MigrationProjectPolicy.self, from: output)
        XCTAssertEqual(loaded.schemaVersion, 2)
        XCTAssertEqual(loaded.builtinOverrides.count, MigrationProjectPolicyStore.profiles.count)
        XCTAssertEqual(loaded.customProjects.first?.id, item.id)
        XCTAssertNotNil(defaults.data(forKey: "migration_custom_items_v1"))
    }
    func testImportMergeRequiresReviewAndPreservesUnmentionedLocalProjects() throws {
        let store = store()
        let local = MigrationProjectPolicy.Project(id: UUID(), name: "Local", path: "~/local")
        try store.saveProject(local)
        let imported = MigrationProjectPolicy.Project(id: UUID(), name: "Shared", path: "~/shared")
        let incoming = MigrationProjectPolicy(builtinOverrides: ["userCache": false], customProjects: [imported])
        let preview = try store.preview(data(incoming))
        XCTAssertEqual(try store.load().customProjects, [local])
        XCTAssertEqual(preview.changes.count, 2)
        try store.apply(preview)
        XCTAssertEqual(Set(try store.load().customProjects.map(\.id)), Set([local.id, imported.id]))
        XCTAssertFalse(store.isEnabled(.userCache, in: try store.load()))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("shared").path))
        try store.restorePrevious()
        XCTAssertEqual(try store.load().customProjects, [local])
    }
    func testStalePreviewDoesNotOverwriteNewerChanges() throws {
        let store = store()
        let preview = try store.preview(data(.init(builtinOverrides: ["userCache": false])))
        try store.setEnabled("developerData", enabled: false)
        XCTAssertThrowsError(try store.apply(preview))
        XCTAssertFalse(store.isEnabled(.developerData, in: try store.load()))
        XCTAssertTrue(store.isEnabled(.userCache, in: try store.load()))
    }
    func testInvalidFutureOrConflictingImportsLeaveCurrentPolicyUntouched() throws {
        let store = store(), before = try store.exportData()
        XCTAssertThrowsError(try store.preview(Data("{invalid".utf8)))
        var future = MigrationProjectPolicy(); future.schemaVersion = 99
        XCTAssertThrowsError(try store.preview(data(future)))
        XCTAssertThrowsError(try store.preview(data(.init(builtinOverrides: ["arbitraryScript": true]))))
        let id = UUID()
        XCTAssertThrowsError(try store.preview(data(.init(customProjects: [
            .init(id: id, name: "One", path: "~/one"), .init(id: id, name: "Two", path: "~/two")]))))
        XCTAssertThrowsError(try store.preview(data(.init(customProjects: [
            .init(id: UUID(), name: "One", path: "~/one"), .init(id: UUID(), name: "Two", path: "~/one")]))))
        XCTAssertThrowsError(try store.preview(data(.init(customProjects: [.init(id: UUID(), name: "Bad", path: "/System/data")]))))
        XCTAssertThrowsError(try store.preview(data(.init(customProjects: [.init(id: UUID(), name: "Bad", path: "~/one/../two")]))))
        XCTAssertThrowsError(try store.preview(Data(repeating: 32, count: 4 * 1024 * 1024 + 1)))
        XCTAssertEqual(try store.exportData(), before)
    }
    func testVersionOneAndCatalogUpgradePreserveOverridesAndIdentity() throws {
        let store = store(), id = UUID()
        let legacy: [String: Any] = ["schemaVersion": 1, "builtinOverrides": ["npmCache": false],
            "customItems": [["id": id.uuidString, "name": "Edited Xcode", "sourcePath": home.appendingPathComponent("custom-builds").path,
                "replacesID": "xcodeData:" + home.appendingPathComponent("Library/Developer/Xcode").path]]]
        let preview = try store.preview(JSONSerialization.data(withJSONObject: legacy))
        try store.apply(preview)
        let loaded = try store.load()
        XCTAssertEqual(loaded.customProjects.first?.id, id)
        XCTAssertEqual(loaded.customProjects.first?.replacesID, "developerData:~/Library/Developer")
        XCTAssertFalse(store.isEnabled(.npmCache, in: loaded))
        var old = loaded; old.catalogRevision = 1
        defaults.set(try data(old), forKey: MigrationProjectPolicyStore.key)
        let upgraded = try store.load()
        XCTAssertEqual(upgraded.catalogRevision, MigrationProjectPolicy.catalogRevision)
        XCTAssertEqual(upgraded.customProjects, loaded.customProjects)
        XCTAssertFalse(store.isEnabled(.npmCache, in: upgraded))
        XCTAssertTrue(store.isEnabled(.developerData, in: upgraded))
        let backup = try XCTUnwrap(defaults.data(forKey: MigrationProjectPolicyStore.backupKey))
        XCTAssertEqual(try JSONDecoder().decode(MigrationProjectPolicy.self, from: backup), old)
    }
    func testReimportingUnchangedExportHasNoEffectiveChanges() throws {
        let store = store()
        let preview = try store.preview(store.exportData())
        XCTAssertTrue(preview.changes.isEmpty)
    }
    func testDisabledProjectKeepsItsLocalAuthorizationWhenAnotherProjectIsSaved() throws {
        let custom = MigrationCustomItemStore(defaults: defaults, allowed: { _ in true })
        let parent = MigrationLocation(path: home.path, bookmark: Data([7, 8]))
        let first = home.appendingPathComponent("first"), second = home.appendingPathComponent("second")
        try custom.save(name: "First", source: first, parent: parent, replacing: nil)
        let id = try XCTUnwrap(custom.policies.load().customProjects.first?.id)
        try custom.policies.setEnabled(id.uuidString, enabled: false)
        try custom.save(name: "Second", source: second, parent: parent, replacing: nil)
        try custom.policies.setEnabled(id.uuidString, enabled: true)
        XCTAssertEqual(try custom.load().first { $0.id == id }?.parent.bookmark, parent.bookmark)
    }
    func testCorruptLocalPolicyIsNotSilentlyReset() throws {
        let corrupt = Data("broken policy".utf8)
        defaults.set(corrupt, forKey: MigrationProjectPolicyStore.key)
        XCTAssertThrowsError(try store().load())
        XCTAssertEqual(defaults.data(forKey: MigrationProjectPolicyStore.key), corrupt)
    }
    func testDisablingParentDoesNotResurrectItsLegacyChild() throws {
        let root = home.appendingPathComponent("cache"), child = root.appendingPathComponent("huggingface")
        let custom = MigrationCustomItemStore(defaults: defaults, allowed: { _ in true })
        try custom.policies.setEnabled("userCache", enabled: false)
        func candidate(_ profile: MigrationProfile, _ path: URL) -> MigrationCandidate {
            .init(profile: profile, application: .init(name: profile.titleKey, bundleIdentifier: profile.bundleIdentifier!, path: ""),
                sourcePath: path.path, resolvedDataPath: path.path, state: .ready, estimatedBytes: nil, estimateIsPartial: true)
        }
        XCTAssertTrue(try custom.merge([candidate(.userCache, root), candidate(.huggingFaceCache, child)]).isEmpty)
    }
}
