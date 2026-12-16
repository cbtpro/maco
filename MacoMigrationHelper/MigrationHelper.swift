import AppKit
import Foundation
import Security

private final class MigrationHelperDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let parent = Bundle.main.object(forInfoDictionaryKey: "MacoParentBundleIdentifier") as? String,
              let team = Bundle.main.object(forInfoDictionaryKey: "MacoDevelopmentTeam") as? String,
              BackgroundClientIdentity.accepts(connection, parent: parent, team: team) else { return false }
        connection.exportedInterface = NSXPCInterface(with: MacoHelperXPC.self)
        let service = MigrationApplicationControlService(parentIdentifier: parent, clientPID: connection.processIdentifier)
        connection.exportedObject = service
        connection.invalidationHandler = { service.cancelBackgroundJob(); service.cancelVerification() }
        connection.interruptionHandler = { service.cancelBackgroundJob(); service.cancelVerification() }
        connection.resume()
        return true
    }
}

private final class MigrationApplicationControlService: NSObject, MacoHelperXPC {
    private var directoryGrantLease: SandboxDirectoryLease?
    func authorizeDirectories(_ data: Data, reply: @escaping (String?) -> Void) {
        do { directoryGrantLease = try SandboxDirectoryGrants.install(data); reply(nil) } catch { reply(error.localizedDescription) }
    }
    func readSubscriptionUsage(reply: @escaping (Data?, String?) -> Void) {
        Task.detached(priority: .utility) {
            do {
                let directoryLease = try SandboxDirectoryGrants.acquire()
                defer { withExtendedLifetime(directoryLease) {} }
                reply(try CodexUsageQuery.read(), nil)
            }
            catch CodexUsageQueryError.missing { reply(nil, "codexMissing") }
            catch CodexUsageQueryError.timeout { reply(nil, "codexTimeout") }
            catch { reply(nil, "codexUnavailable") }
        }
    }
    func systemSnapshot(reply: @escaping (Data?, String?) -> Void) {
        Task.detached(priority: .utility) {
            do { reply(try JSONEncoder().encode(SystemMetricsSampler.sample()), nil) }
            catch { reply(nil, error.localizedDescription) }
        }
    }
    func probeNetwork(_ data: Data, reply: @escaping (Data?, String?) -> Void) {
        guard data.count <= 8192 else { reply(nil, BackgroundTaskError.invalidConfiguration.localizedDescription); return }
        Task.detached(priority: .utility) {
            do {
                let request = try JSONDecoder().decode(BackgroundNetworkRequest.self, from: data)
                reply(try JSONEncoder().encode(await NetworkProbeExecutor.probe(request)), nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }
    private let verification: MigrationVerificationService
    func startVerification(_ data: Data, reply: @escaping (String?) -> Void) {
        do { try verification.start(data); reply(nil) } catch { reply(error.localizedDescription) }
    }
    func verificationStatus(reply: @escaping (Data?) -> Void) { reply(verification.snapshot()) }
    func verificationManifestChunk(_ offset: Int, reply: @escaping (Data?) -> Void) { reply(verification.chunk(offset)) }
    func setVerificationPaused(_ paused: Bool) { verification.setPaused(paused) }
    func cancelVerification() { verification.cancel() }
    private let jobs: MigrationBackgroundJobService
    func startBackgroundJob(_ data: Data, reply: @escaping (String?) -> Void) {
        do { try jobs.start(data); reply(nil) } catch { reply(error.localizedDescription) }
    }
    func backgroundJobStatus(reply: @escaping (Data?) -> Void) { reply(jobs.snapshot()) }
    func cancelBackgroundJob() { jobs.cancel() }
    func setBackgroundJobPaused(_ paused: Bool) { jobs.setPaused(paused) }
    private let parentIdentifier: String
    init(parentIdentifier: String, clientPID: Int32) { self.parentIdentifier = parentIdentifier; jobs = MigrationBackgroundJobService(clientPID: clientPID); verification = MigrationVerificationService(clientPID: clientPID) }

    func quitApplication(bundleIdentifier: String, applicationPath: String, profile: String, reply: @escaping (String?) -> Void) {
        guard DistributionCapabilities.controlsOtherApplications else { reply(L10n.tr(DistributionCapabilities.manualProcessPreparation)); return }
        Task { @MainActor in
            let url = URL(fileURLWithPath: applicationPath).resolvingSymlinksInPath()
            guard let migrationProfile = MigrationProfile(rawValue: profile),
                  migrationProfile == .generic || migrationProfile.bundleIdentifier == bundleIdentifier,
                  url.pathExtension.lowercased() == "app", !url.path.hasPrefix("/System/"),
                  (!bundleIdentifier.hasPrefix("com.apple.") || (migrationProfile.bundleIdentifier == "com.apple.dt.Xcode" && bundleIdentifier == "com.apple.dt.Xcode")), bundleIdentifier != parentIdentifier,
                  Bundle(url: url)?.bundleIdentifier == bundleIdentifier else {
                reply("只能退出明确选择的非系统应用。")
                return
            }
            if bundleIdentifier == "com.apple.dt.Xcode" {
                let trusted = await Task.detached(priority: .utility) {
                    MigrationApplicationSignature.isTrustedXcode(at: url)
                }.value
                guard trusted else {
                    reply("Xcode 必须通过 Apple 签名验证。")
                    return
                }
            }
            func running() -> [NSRunningApplication] {
                NSWorkspace.shared.runningApplications.filter { app in
                    guard !app.isTerminated,
                          MigrationProcessPolicy.isLiveApplicationProcess(app.processIdentifier, applicationPath: url.path) else { return false }
                    if app.bundleURL?.resolvingSymlinksInPath() == url { return true }
                    return app.executableURL?.resolvingSymlinksInPath().path.hasPrefix(url.path + "/") == true
                }
            }
            for application in running() { _ = application.terminate() }
            for _ in 0..<200 {
                if running().isEmpty { reply(nil); return }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            reply("应用未退出，请保存工作并退出应用后重试；不会强制结束进程。")
        }
    }
    /// Explicit user action only. No SIGKILL, no service unload, no simulator erase.
    func stopDeveloperTasks(applicationPath: String, reply: @escaping (String?) -> Void) {
        guard DistributionCapabilities.controlsOtherApplications else { reply(L10n.tr(DistributionCapabilities.manualProcessPreparation)); return }
        Task { @MainActor in
            let xcode = URL(fileURLWithPath: applicationPath).resolvingSymlinksInPath()
            guard await Task.detached(priority: .utility, operation: { MigrationApplicationSignature.isTrustedXcode(at: xcode) }).value else {
                reply("Xcode 必须通过 Apple 签名验证。"); return
            }
            let apps = NSWorkspace.shared.runningApplications.filter {
                guard let path = $0.bundleURL?.resolvingSymlinksInPath().path else { return false }
                guard path == xcode.path || path.hasPrefix(xcode.path + "/Contents/") else { return false }
                var executable = [CChar](repeating: 0, count: 4096)
                guard proc_pidpath($0.processIdentifier, &executable, UInt32(executable.count)) > 0 else { return false }
                return MigrationSystemProcessPolicy.isMainDeveloperApplication(String(cString: executable),
                    bundleIdentifier: $0.bundleIdentifier ?? "", xcodePath: xcode.path)
            }
            for app in apps { _ = app.terminate() }
            for _ in 0..<100 {
                if apps.allSatisfy({ $0.isTerminated || !MigrationProcessPolicy.isLiveApplicationProcess($0.processIdentifier, applicationPath: $0.bundleURL?.path ?? xcode.path) }) { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard apps.allSatisfy({ $0.isTerminated || !MigrationProcessPolicy.isLiveApplicationProcess($0.processIdentifier, applicationPath: $0.bundleURL?.path ?? xcode.path) }) else {
                reply("开发应用未正常退出，请先保存工作后重试。"); return
            }
            let result: String? = await Task.detached(priority: .utility) {
                do {
                    let tool = xcode.appendingPathComponent("Contents/Developer/usr/bin/simctl")
                    let process = Process()
                    process.executableURL = tool; process.arguments = ["shutdown", "all"]
                    var environment = ProcessInfo.processInfo.environment
                    environment["DEVELOPER_DIR"] = xcode.appendingPathComponent("Contents/Developer").path
                    process.environment = environment
                    process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
                    try process.run()
                    // Bound a stuck simctl without escalating to SIGKILL.
                    let deadline = Date().addingTimeInterval(30)
                    while process.isRunning && Date() < deadline { try await Task.sleep(nanoseconds: 100_000_000) }
                    guard !process.isRunning else { process.terminate(); return "模拟器正常关闭超时，请手动退出后重试。" }
                    guard process.terminationStatus == 0 else { return "模拟器正常关闭失败，请检查 Xcode 的模拟器状态。" }
                    let capacity = proc_listallpids(nil, 0) + 128
                    var pids = [Int32](repeating: 0, count: Int(capacity))
                    let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.stride))
                    guard count >= 0, count < capacity else { return "无法检查后台任务，已停止迁移。" }
                    for pid in pids.prefix(Int(count)) where pid > 1 {
                        var info = proc_bsdinfo()
                        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size, info.pbi_uid == getuid() else { continue }
                        var path = [CChar](repeating: 0, count: 4096)
                        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
                        let executable = String(cString: path)
                        guard MigrationSystemProcessPolicy.isDeveloperService(executable, xcodePath: xcode.path), MigrationSystemProcessPolicy.isTrustedAppleProcess(pid: pid) else { continue }
                        // SIGTERM allows the service to close its files normally. Check identity
                        // again immediately before signalling to reduce the PID-reuse window.
                        var current = [CChar](repeating: 0, count: 4096)
                        guard proc_pidpath(pid, &current, UInt32(current.count)) > 0, String(cString: current) == executable else { continue }
                        if kill(pid, SIGTERM) != 0, errno != ESRCH { return "开发后台服务未能正常停止，请查看占用检查结果。" }
                        MigrationLog.shared.write("developer.normal_stop", fields: ["pid": pid, "executable": executable, "signal": "SIGTERM"])
                    }
                    return nil
                } catch { return error.localizedDescription }
            }.value
            if let result { reply(result); return }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            reply(nil)
        }
    }

    func inspectWallpaperCaches(reply: @escaping (Data?, String?) -> Void) {
        // No path/command arguments: only this account's fixed wallpaper locations can be read.
        Task.detached(priority: .utility) {
            do {
                let directoryLease = try SandboxDirectoryGrants.acquire()
                defer { withExtendedLifetime(directoryLease) {} }
                reply(try JSONEncoder().encode(WallpaperCacheCatalog.scan()), nil)
            }
            catch { reply(nil, error.localizedDescription) }
        }
    }

    func discoverMigrationCandidates(reply: @escaping (Data?, String?) -> Void) {
        Task { @MainActor in
            let identifiers = Set(MigrationProfile.allCases.compactMap(\.bundleIdentifier))
            let apps = identifiers.compactMap { id -> MigrationDiscoveredApp? in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id), let bundle = Bundle(url: url) else { return nil }
                return MigrationDiscoveredApp(name: (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? url.deletingPathExtension().lastPathComponent,
                                               bundleIdentifier: id, path: url.resolvingSymlinksInPath().path)
            }
            do {
                let candidates = try await Task.detached {
                    let directoryLease = try SandboxDirectoryGrants.acquire()
                    defer { withExtendedLifetime(directoryLease) {} }
                    return MigrationCatalog.discover(applications: apps, estimateBudget: 0)
                }.value
                reply(try JSONEncoder().encode(candidates), nil)
            }
            catch { reply(nil, "自动识别未返回有效数据。") }
        }
    }

    func checkMigrationProcesses(profile: String, applicationPath: String, sourcePath: String, originalPath: String?, forCacheCleanup: Bool, stopConflicts: Bool, reply: @escaping (String?) -> Void) {
        guard let profile = MigrationProfile(rawValue: profile),
              sourcePath.hasPrefix(MigrationCatalog.home.path + "/"), URL(fileURLWithPath: sourcePath).standardizedFileURL.path == sourcePath else {
            reply("专属迁移目录与自动识别结果不一致，请重新扫描。")
            return
        }
        guard !forCacheCleanup || profile.rebuildableCachePaths != nil else {
            reply("此项目不支持删除后重新生成。")
            return
        }
        if let originalPath {
            let original = URL(fileURLWithPath: originalPath)
            let prefix = ".maco-original-"
            guard original.deletingLastPathComponent().path == URL(fileURLWithPath: sourcePath).deletingLastPathComponent().path,
                  original.lastPathComponent.hasPrefix(prefix),
                  UUID(uuidString: String(original.lastPathComponent.dropFirst(prefix.count))) != nil else {
                reply("专属迁移目录与自动识别结果不一致，请重新扫描。")
                return
            }
        }
        Task.detached {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/ps")
            process.arguments = ["-axo", "pid=,uid=,comm="]
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0, let lines = String(data: data, encoding: .utf8) else {
                    reply("无法检查后台任务，已停止迁移。")
                    return
                }
                // ps command titles can be rewritten (e.g. "node" or "npm run ..."). Resolve the actual
                // executable without reading argument strings, which may contain credentials.
                var report = MigrationProcessCheckReport()
                for line in lines.split(separator: "\n") {
                    let columns = line.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
                    guard columns.count == 3, let pid = Int32(columns[0]), UInt32(columns[1]) == getuid() else { continue }
                    if kill(pid, 0) != 0, errno == ESRCH { continue }
                    report.checkedProcesses += 1
                    var buffer = [CChar](repeating: 0, count: 4096)
                    errno = 0
                    let count = proc_pidpath(pid, &buffer, UInt32(buffer.count))
                    let path: String
                    if count > 0 { path = String(cString: buffer) }
                    else {
                        let error = errno
                        if error == ESRCH { continue }
                        var name = [CChar](repeating: 0, count: 256)
                        let length = proc_name(pid, &name, UInt32(name.count))
                        path = length > 0 ? String(cString: name) : L10n.tr("未知进程")
                        if report.issues.count < 64 { report.issues.append(.init(pid: pid, executable: path, stage: .executable, descriptor: nil, errorCode: error == 0 ? EIO : error)) }
                        else { report.truncated = true }
                    }
                    func conflict(_ reason: String) {
                        guard report.conflicts.count < 64 else { report.truncated = true; return }
                        report.conflicts.append(.init(pid: pid, process: URL(fileURLWithPath: path).lastPathComponent, executable: path,
                            application: MigrationProcessConflict.owner(pid: pid, executable: path), reason: reason))
                    }
                    var vnode = proc_vnodepathinfo()
                    errno = 0
                    let size = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnode, Int32(MemoryLayout<proc_vnodepathinfo>.size))
                    if size == MemoryLayout<proc_vnodepathinfo>.size {
                        let directory = withUnsafePointer(to: &vnode.pvi_cdir.vip_path) {
                            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
                        }
                        if MigrationProcessPolicy.workingDirectoryBlocker(executable: path, directory: directory, sourcePath: sourcePath, originalPath: originalPath) != nil {
                            conflict("工作目录位于迁移目录内")
                        }
                    } else if errno != ESRCH {
                        let error = errno == 0 ? EIO : errno
                        if report.issues.count < 64 { report.issues.append(.init(pid: pid, executable: path, stage: .workingDirectory, descriptor: nil, errorCode: error)) }
                        else { report.truncated = true }
                    }
                    if profile == .npmCache,
                       MigrationProcessPolicy.packageManagerTitleBlocker(String(columns[2])) != nil {
                        conflict("包管理任务正在运行")
                    }
                    if MigrationProcessPolicy.requiresOpenFileInspection(profile: profile, executable: path) {
                        let simulatorRoot = profile == .developerData && MigrationSystemProcessPolicy.isCoreSimulatorService(path)
                        let needsTrust = MigrationSystemProcessPolicy.protectedAgents.contains(path) || path == MigrationSystemProcessPolicy.storageObserver || simulatorRoot
                        let trusted = needsTrust && MigrationSystemProcessPolicy.isTrustedAppleProcess(pid: pid)
                        let roots = trusted && simulatorRoot ? [sourcePath + "/CoreSimulator"] + (originalPath.map { [$0 + "/CoreSimulator"] } ?? []) : []
                        let inspection = MigrationOpenFileInspector.inspect(pid: pid, executable: path, sourcePath: sourcePath, originalPath: originalPath,
                            readOnlySystemObserver: trusted && path == MigrationSystemProcessPolicy.storageObserver, readOnlyDirectoryRoots: roots)
                        if inspection.blocker != nil { conflict("打开了迁移目录中的文件") }
                        for issue in inspection.issues {
                            if MigrationSystemProcessPolicy.isAdvisory(issue, trusted: trusted) {
                                if report.advisories == nil { report.advisories = [] }
                                if report.advisories!.count < 64 { report.advisories!.append(issue) } else { report.truncated = true }
                                continue
                            }
                            if report.issues.count < 64 { report.issues.append(issue) }
                            else { report.truncated = true }
                        }
                    }
                    if !MigrationProcessPolicy.blockers(profile: profile, applicationPath: applicationPath, sourcePath: sourcePath,
                        processLines: String(getuid()) + " " + path, userID: getuid(), forCacheCleanup: forCacheCleanup).isEmpty {
                        let source = URL(fileURLWithPath: sourcePath).resolvingSymlinksInPath().path
                        conflict(path.hasPrefix(source + "/") ? "程序位于迁移目录内" : "相关开发或后台任务正在运行")
                    }
                    if kill(pid, 0) != 0, errno == ESRCH {
                        report.conflicts.removeAll { $0.pid == pid }
                        report.issues.removeAll { $0.pid == pid }
                        report.advisories?.removeAll { $0.pid == pid }
                    }
                }
                var seen = Set<String>()
                report.conflicts = report.conflicts.filter { seen.insert(String($0.pid) + ":" + $0.reason).inserted }
                if DistributionCapabilities.controlsOtherApplications && stopConflicts && !forCacheCleanup && !report.conflicts.isEmpty {
                    var stopped = false
                    var attempted = Set<Int32>()
                    for conflict in report.conflicts {
                        let pid = conflict.pid
                        guard attempted.insert(pid).inserted else { continue }
                        var info = proc_bsdinfo()
                        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size, info.pbi_uid == getuid() else { continue }
                        var current = [CChar](repeating: 0, count: 4096)
                        guard proc_pidpath(pid, &current, UInt32(current.count)) > 0, String(cString: current) == conflict.executable else { continue }
                        let executable = conflict.executable
                        let roots = [sourcePath, URL(fileURLWithPath: sourcePath).resolvingSymlinksInPath().path]
                        var actual = roots.contains { executable.hasPrefix($0 + "/") }
                        if !actual {
                            actual = MigrationOpenFileInspector.inspect(pid: pid, executable: executable, sourcePath: sourcePath).blocker != nil
                        }
                        if !actual {
                            var vnode = proc_vnodepathinfo()
                            if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnode, Int32(MemoryLayout<proc_vnodepathinfo>.size)) == MemoryLayout<proc_vnodepathinfo>.size {
                                let cwd = withUnsafePointer(to: &vnode.pvi_cdir.vip_path) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
                                actual = MigrationProcessPolicy.workingDirectoryBlocker(executable: executable, directory: cwd, sourcePath: sourcePath, originalPath: nil) != nil
                            }
                        }
                        guard MigrationSystemProcessPolicy.canNormallyStop(pid: pid, executable: executable, owner: conflict.application, hasActualSourceUse: actual) else { continue }
                        // Compare the creation timestamp after re-inspection, before signalling.
                        var live = proc_bsdinfo()
                        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &live, Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size,
                              live.pbi_start_tvsec == info.pbi_start_tvsec, live.pbi_start_tvusec == info.pbi_start_tvusec else { continue }
                        let hasApp = await MainActor.run { () -> Bool in
                            guard let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier != nil else { return false }
                            _ = app.terminate(); return true
                        }
                        if !hasApp, kill(pid, SIGTERM) != 0, errno != ESRCH { continue }
                        MigrationLog.shared.write("process.normal_stop", fields: ["pid": pid, "executable": executable, "source": sourcePath, "method": hasApp ? "terminate" : "SIGTERM"])
                        stopped = true
                    }
                    if stopped {
                        try await Task.sleep(nanoseconds: 2_000_000_000)
                        self.checkMigrationProcesses(profile: profile.rawValue, applicationPath: applicationPath, sourcePath: sourcePath, originalPath: originalPath, forCacheCleanup: forCacheCleanup, stopConflicts: false, reply: reply)
                        return
                    }
                }
                reply(try report.encodedResponse())
            } catch { reply("无法检查后台任务，已停止迁移。") }
        }
    }

}

@main
private struct MigrationHelperMain {
    static func main() {
        let listener = NSXPCListener.service()
        let delegate = MigrationHelperDelegate()
        listener.delegate = delegate
        listener.resume()
        withExtendedLifetime(delegate) { RunLoop.current.run() }
    }
}
