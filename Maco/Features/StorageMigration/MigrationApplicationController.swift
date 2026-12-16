import AppKit
import Foundation
import Security

@MainActor
final class MigrationApplicationController: MigrationApplicationControlling, MigrationDiscovering {
    nonisolated static func inspect(_ url: URL, profile: MigrationProfile = .generic) throws -> MigrationApplication {
        let url = url.resolvingSymlinksInPath()
        guard url.pathExtension.lowercased() == "app", let bundle = Bundle(url: url),
              let id = bundle.bundleIdentifier, (!id.hasPrefix("com.apple.") || (profile.bundleIdentifier == "com.apple.dt.Xcode" && id == "com.apple.dt.Xcode")), id != Bundle.main.bundleIdentifier,
              !url.path.hasPrefix("/System/") else { throw MigrationFailure("请选择非系统应用，不能迁移 Maco 自身。") }
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let information = info as? [String: Any] else {
            throw MigrationFailure("无法验证应用签名信息，暂不支持通用迁移。")
        }
        let entitlements = information[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        guard entitlements?["com.apple.security.app-sandbox"] as? Bool != true || profile == .dockerDesktop else {
            throw MigrationFailure("该应用使用沙盒，通用符号链接不能授予外置目录访问权，请等待专属适配。")
        }
        let helperFolders = ["LaunchServices", "LaunchAgents", "LaunchDaemons", "LoginItems"]
        let hasServices = helperFolders.contains { name in
            let path = url.appendingPathComponent("Contents/Library/" + name).path
            return ((try? FileManager.default.contentsOfDirectory(atPath: path))?.isEmpty == false)
        }
        if profile != .generic {
            guard id == profile.bundleIdentifier else { throw MigrationFailure("应用身份与专属迁移类型不匹配。") }
            if id == "com.apple.dt.Xcode" {
                guard MigrationApplicationSignature.isTrustedXcode(at: url) else {
                    throw MigrationFailure("Xcode 必须通过 Apple 签名验证。")
                }
            }
        }
        guard profile != .generic || (!hasServices && bundle.object(forInfoDictionaryKey: "SMPrivilegedExecutables") == nil) else {
            throw MigrationFailure("该应用包含独立后台服务，需要专属迁移适配。")
        }
        return MigrationApplication(name: (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? url.deletingPathExtension().lastPathComponent,
                                    bundleIdentifier: id, path: url.path)
    }

    func isRunning(_ application: MigrationApplication) -> Bool {
        guard !application.path.isEmpty else { return false }
        let url = URL(fileURLWithPath: application.path).resolvingSymlinksInPath()
        return NSWorkspace.shared.runningApplications.contains { app in
            !app.isTerminated && MigrationProcessPolicy.isLiveApplicationProcess(app.processIdentifier, applicationPath: url.path) && (app.bundleURL?.resolvingSymlinksInPath() == url ||
                                 app.executableURL?.resolvingSymlinksInPath().path.hasPrefix(url.path + "/") == true)
        }
    }

    func scan() async throws -> [MigrationCandidate] {
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" { return [] }
        let data: Data = try await call { proxy, finish in
            proxy.discoverMigrationCandidates { data, error in
                Task { @MainActor in
                    if let error { finish(.failure(MigrationFailure(error))) }
                    else if let data { finish(.success(data)) }
                    else { finish(.failure(MigrationFailure("自动识别未返回有效数据。"))) }
                }
            }
        }
        return try JSONDecoder().decode([MigrationCandidate].self, from: data)
    }

    func wallpaperCaches() async throws -> [WallpaperCacheSummary] {
        let data: Data = try await call { proxy, finish in
            proxy.inspectWallpaperCaches { data, error in
                Task { @MainActor in
                    if let error { finish(.failure(MigrationFailure(message: error))) }
                    else if let data { finish(.success(data)) }
                    else { finish(.failure(MigrationFailure("视频壁纸扫描未返回数据。"))) }
                }
            }
        }
        return try JSONDecoder().decode([WallpaperCacheSummary].self, from: data)
    }

    func validateSource(_ request: MigrationRequest) async throws {
        guard request.profile != .generic else { return }
        if request.profile == .nvmVersions, request.application.path.isEmpty,
           MigrationCatalog.permits(.nvmVersions, bundleIdentifier: request.application.bundleIdentifier, source: request.source),
           MigrationCatalog.sourcePaths(for: .nvmVersions).contains(where: { $0.deletingLastPathComponent().path == request.source.path }) { return }
        let candidates = try await scan()
        guard candidates.contains(where: { $0.state != .unavailable && $0.profile == request.profile && $0.sourcePath == request.source.path &&
            $0.application.bundleIdentifier == request.application.bundleIdentifier && $0.application.path == request.application.path }) else {
            throw MigrationFailure("专属迁移目录与自动识别结果不一致，请重新扫描。")
        }
    }

    func quit(_ application: MigrationApplication) async throws { try await quit(application, profile: .generic) }

    func prepareForMigration(_ request: MigrationRequest) async throws {
        if !DistributionCapabilities.controlsOtherApplications {
            try await checkProcesses(request, originalPath: nil)
            return
        }
        if request.profile == .developerData, !request.application.path.isEmpty {
            // This handles Xcode, Simulator and recognized developer daemons together.
            // A background ibtoold can belong to Xcode's bundle without being a GUI app.
            try await stopDeveloperTasks(request)
        } else if !(request.profile.allowsMissingApplication && request.application.path.isEmpty) {
            try await quit(request.application, profile: request.profile)
        }
        let report = try await inspectProcesses(request, stoppingConflicts: true)
        guard report.canProceed else { throw MigrationFailure(message: report.failureMessage) }
    }

    func prepareForCacheCleanup(_ request: MigrationRequest) async throws {
        if !DistributionCapabilities.controlsOtherApplications {
            guard request.profile.rebuildableCachePaths != nil else { throw MigrationFailure("此项目不支持删除后重新生成。") }
            try await checkProcesses(request, originalPath: nil, forCacheCleanup: true)
            return
        }
        guard request.profile.rebuildableCachePaths != nil else { throw MigrationFailure("此项目不支持删除后重新生成。") }
        if !(request.profile.allowsMissingApplication && request.application.path.isEmpty) {
            try await quit(request.application, profile: request.profile)
        }
        try await checkProcesses(request, originalPath: nil, forCacheCleanup: true)
    }

    func ensureQuiescent(_ request: MigrationRequest) async throws {
        try await checkProcesses(request, originalPath: nil)
    }

    func ensureQuiescent(_ request: MigrationRequest, retainingOriginal original: URL) async throws {
        try await checkProcesses(request, originalPath: original.path)
    }

    /// Separate explicit UI action; ordinary inspection never stops a process.
    func stopDeveloperTasks(_ request: MigrationRequest) async throws {
        guard request.profile == .developerData else { throw MigrationFailure("此操作仅适用于 Apple 开发数据。") }
        MigrationLog.shared.write("developer.stop_requested", fields: ["source": request.source.path])
        let _: Bool = try await call(timeoutSeconds: 180) { proxy, finish in
            proxy.stopDeveloperTasks(applicationPath: request.application.path) { error in
                Task { @MainActor in
                    if let error { finish(.failure(MigrationFailure(message: error))) }
                    else { finish(.success(true)) }
                }
            }
        }
        MigrationLog.shared.write("developer.stop_completed", fields: ["source": request.source.path])
    }

    /// Pure inspection: never calls the application quit path or moves data.
    func inspectProcesses(_ request: MigrationRequest, originalPath: String? = nil, forCacheCleanup: Bool = false, stoppingConflicts: Bool = false) async throws -> MigrationProcessCheckReport {
        let report: MigrationProcessCheckReport = try await call { proxy, finish in
            proxy.checkMigrationProcesses(profile: request.profile.rawValue, applicationPath: request.application.path, sourcePath: request.source.path, originalPath: originalPath, forCacheCleanup: forCacheCleanup, stopConflicts: stoppingConflicts && DistributionCapabilities.controlsOtherApplications) { response in
                Task { @MainActor in
                    do { finish(.success(try MigrationProcessCheckReport.decodeResponse(response))) }
                    catch { finish(.failure(error)) }
                }
            }
        }
        MigrationLog.shared.write("process.inspection", fields: ["checked": report.checkedProcesses, "truncated": report.truncated,
            "conflicts": report.conflicts.map { ["pid": $0.pid, "process": $0.process, "executable": $0.executable, "reason": $0.reason] as [String: Any] },
            "advisories": (report.advisories ?? []).map { ["pid": $0.pid, "process": $0.process, "stage": $0.stage.rawValue, "errno": $0.errorCode] as [String: Any] },
            "issues": report.issues.map { ["pid": $0.pid, "process": $0.process, "executable": $0.executable, "stage": $0.stage.rawValue,
                "descriptor": $0.descriptor ?? -1, "errno": $0.errorCode] as [String: Any] }])
        return report
    }
    private func checkProcesses(_ request: MigrationRequest, originalPath: String?, forCacheCleanup: Bool = false) async throws {
        let report = try await inspectProcesses(request, originalPath: originalPath, forCacheCleanup: forCacheCleanup)
        guard report.canProceed else { throw MigrationFailure(message: report.failureMessage) }
    }

    private func quit(_ application: MigrationApplication, profile: MigrationProfile) async throws {
        let checked = try await Task.detached(priority: .utility) {
            try Self.inspect(URL(fileURLWithPath: application.path), profile: profile)
        }.value
        guard checked.bundleIdentifier == application.bundleIdentifier else { throw MigrationFailure("应用身份已变化，请重新选择。") }
        guard isRunning(application) else { return }
        // Xcode has a large sealed resource tree; full signature validation can exceed 25 seconds.
        let _: Bool = try await call(timeoutSeconds: profile.bundleIdentifier == "com.apple.dt.Xcode" ? 120 : 25) { proxy, finish in
            proxy.quitApplication(bundleIdentifier: application.bundleIdentifier, applicationPath: application.path, profile: profile.rawValue) { error in
                Task { @MainActor in
                    if let error { finish(.failure(MigrationFailure(error))) }
                    else { finish(.success(true)) }
                }
            }
        }
    }

    private func call<T>(timeoutSeconds: UInt64 = 25, _ operation: @escaping (MacoHelperXPC, @escaping (Result<T, Error>) -> Void) -> Void) async throws -> T {
        #if MACO_TEST_HOST
        throw MigrationFailure("测试宿主不能控制真实应用。")
        #else
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
            throw MigrationFailure("预览或测试不能访问真实迁移目录。")
        }
        guard let identifier = Bundle.main.bundleIdentifier else { throw MigrationFailure("无法确定应用身份。") }
        let connection = NSXPCConnection(serviceName: identifier + ".migration-helper")
        connection.remoteObjectInterface = NSXPCInterface(with: MacoHelperXPC.self)
        connection.resume()
        do { try await SandboxDirectoryGrantClient.authorize(connection) }
        catch { connection.invalidate(); throw error }
        return try await withCheckedThrowingContinuation { continuation in
            var finished = false
            var timeout: Task<Void, Never>?
            func finish(_ result: Result<T, Error>) {
                guard !finished else { return }
                finished = true
                timeout?.cancel()
                connection.invalidate()
                continuation.resume(with: result)
            }
            connection.interruptionHandler = { Task { @MainActor in finish(.failure(MigrationFailure("退出应用辅助进程中断，请确认应用已退出后重试。"))) } }
            connection.invalidationHandler = { Task { @MainActor in finish(.failure(MigrationFailure("无法连接退出应用辅助进程，请使用完整签名版本。"))) } }
            timeout = Task { @MainActor in
                do { try await Task.sleep(nanoseconds: timeoutSeconds * 1_000_000_000) }
                catch { return }
                finish(.failure(MigrationFailure("辅助进程请求超时，请重试。")))
            }
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in Task { @MainActor in finish(.failure(error)) } }) as? MacoHelperXPC else {
                finish(.failure(MigrationFailure("无法连接退出应用辅助进程，请使用完整签名版本。")))
                return
            }
            operation(proxy, finish)
        }
        #endif
    }
}
