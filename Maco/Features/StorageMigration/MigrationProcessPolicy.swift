import Darwin
import Foundation
import Security

/// Read-only process matching. It never kills build jobs, emulators, adb or Docker services.
enum MigrationProcessPolicy {
    static let busyMessageKey = "进程或终端仍在使用数据：%@。请保存工作，结束相关任务，或将终端切换到其他目录后重试。"
    static func packageManagerTitleBlocker(_ title: String) -> String? {
        guard let first = title.split(whereSeparator: { $0.isWhitespace }).first else { return nil }
        let name = URL(fileURLWithPath: String(first)).lastPathComponent
        return ["npm", "npx", "yarn", "pnpm", "corepack"].contains(name) ? name : nil
    }

    static func requiresOpenFileInspection(profile: MigrationProfile, executable: String) -> Bool {
        let name = URL(fileURLWithPath: executable).lastPathComponent
        // The shared cache can be used by any app, beyond named AI tools.
        return [.userCache, .developerData].contains(profile) || ["node", "nodejs"].contains(name) ||
            (profile == .harmonySDK && name == "java") ||
            (profile == .xcodeDeviceSupport && name == "devicectl") ||
            (profile == .androidAVD && name == "adb")
    }

    /// AppKit can retain an exited application's entry. Check the live PID/image before
    /// waiting for termination, and do not mistake a reused PID for the old application.
    static func isLiveApplicationProcess(_ pid: Int32, applicationPath: String) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) != 0, errno == ESRCH { return false }
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return true } // Unknown live identity remains blocked.
        let executable = URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
        let application = URL(fileURLWithPath: applicationPath).resolvingSymlinksInPath().path
        return executable.hasPrefix(application + "/")
    }

    static func workingDirectoryBlocker(executable: String, directory: String, sourcePath: String, originalPath: String?) -> String? {
        guard !directory.isEmpty else { return nil }
        let working = URL(fileURLWithPath: directory).standardizedFileURL.path
        let source = URL(fileURLWithPath: sourcePath).standardizedFileURL
        let roots = [source.path, source.resolvingSymlinksInPath().path] + (originalPath.map { [$0] } ?? [])
        guard roots.contains(where: { working == $0 || working.hasPrefix($0 + "/") }) else { return nil }
        return "cwd:" + URL(fileURLWithPath: executable).lastPathComponent
    }
    static func blockers(profile: MigrationProfile, applicationPath: String, sourcePath: String,
                         processLines: String, userID: UInt32, forCacheCleanup: Bool = false) -> [String] {
        var names = Set<String>()
        let application = applicationPath.isEmpty ? nil : URL(fileURLWithPath: applicationPath).resolvingSymlinksInPath().path
        let source = URL(fileURLWithPath: sourcePath).resolvingSymlinksInPath().path
        for line in processLines.split(separator: "\n") {
            let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard parts.count == 2, UInt32(parts[0]) == userID else { continue }
            let executable = String(parts[1]).trimmingCharacters(in: .whitespaces)
            let path = URL(fileURLWithPath: executable).resolvingSymlinksInPath().path
            let name = URL(fileURLWithPath: executable).lastPathComponent
            let insideApplication = application.map { path.hasPrefix($0 + "/") } ?? false
            let insideSource = path.hasPrefix(source + "/")
            // A Node name alone never establishes use of any migration source.
            // Exact executable ownership, descriptors and cwd remain checked globally.
            if ["node", "nodejs"].contains(name) {
                if insideSource || insideApplication { names.insert(name) }
                continue
            }
            // An idle adb server belongs to the SDK, not the AVD images. Its actual
            // descriptors/cwd are inspected for AVD operations; SDK migration still blocks it.
            if profile == .androidAVD && name == "adb" {
                if insideSource { names.insert(name) }
                continue
            }
            let packageJob = ["npm", "npx", "yarn", "pnpm", "corepack"].contains(name) || ["npm ", "npx ", "yarn ", "pnpm "].contains { name.hasPrefix($0) }
            let blocked: Bool
            switch profile {
            case .userCache, .huggingFaceCache:
                let python = name == "python" || name.hasPrefix("python3") || name.hasPrefix("python2") || name.hasPrefix("ipython")
                let aiJob = ["hf", "hf-xet", "huggingface-cli", "unsloth", "unsloth-studio", "lms", "llmster", "LM Studio", "llama-server", "llama-cli", "mlx_lm.server", "mlx_lm.generate"].contains(name)
                    || name.hasPrefix("jupyter") || name.hasPrefix("LM Studio Helper") || path.contains("/LM Studio.app/Contents/")
                blocked = insideSource || python || aiJob
            case .generic: blocked = insideApplication || insideSource
            case .androidData, .androidUserData, .androidSDK, .androidAVD:
                blocked = insideApplication || insideSource || ["adb", "emulator", "sdkmanager", "avdmanager", "java"].contains(name) || name.hasPrefix("qemu-system-")
            case .harmonySDK:
                blocked = insideApplication || insideSource ||
                    ["hdc", "hdc_std", "hvigor", "hvigorw", "ohpm", "sdkmgr", "sdkmanager", "emulator", "Emulator", "deveco-emulator"].contains(name) ||
                    name.hasPrefix("qemu-system-")
            case .xcodeDeviceSupport:
                // A devicectl console can outlive a launch without reading iOS DeviceSupport.
                // Check its actual descriptors/cwd in the helper, while retaining debugger blockers.
                blocked = (insideApplication && name != "devicectl") || insideSource || ["xcodebuild", "XCBBuildService", "swift-frontend", "clang", "clang++", "ibtoold", "actool", "debugserver", "lldb", "lldb-rpc-server", "XcodeDeviceMonitor"].contains(name)
            case .developerData:
                blocked = insideApplication || insideSource || ["xcodebuild", "XCBBuildService", "swift-frontend", "clang", "clang++", "ibtoold", "actool", "devicectl", "debugserver", "lldb", "lldb-rpc-server", "XcodeDeviceMonitor", "Simulator", "SimulatorBridge", "simctl", "launchd_sim"].contains(name)
            case .xcodeData, .xcodeDerivedData, .xcodeArchives:
                blocked = insideApplication || ["xcodebuild", "XCBBuildService", "swift-frontend", "clang", "clang++", "ibtoold", "actool", "devicectl", "debugserver", "lldb", "lldb-rpc-server", "XcodeDeviceMonitor"].contains(name)
            case .npmCache:
                // Ordinary Node servers do not imply npm cache use. The helper checks
                // actual descriptors/cwd and preserves rewritten package-manager titles.
                blocked = insideSource || packageJob
            case .nvmCache:
                // Running an installed Node version does not consume nvm's download archives.
                // Both migration and cleanup inspect actual open files and working directories.
                blocked = insideSource || packageJob || ["curl", "wget", "tar", "xz", "make", "gmake", "cc", "c++", "clang", "clang++", "gcc", "g++"].contains(name)
            case .nvmVersions:
                blocked = insideSource || packageJob || ["curl", "wget", "tar", "xz", "make", "gmake", "cc", "c++", "clang", "clang++", "gcc", "g++"].contains(name)
            case .vscodeData, .vscodeExtensions:
                blocked = insideApplication || insideSource || name == "code"
            case .dockerDesktop:
                blocked = insideApplication || ["com.docker.backend", "com.docker.virtualization", "com.docker.driver.amd64-linux", "vpnkit", "hyperkit"].contains(name)
            }
            if blocked { names.insert(name) }
        }
        return names.sorted()
    }
}

/// Narrow syscall adapter enables deterministic permission/race tests without real processes.
struct MigrationDescriptorAPI {
    var list: (Int32, UnsafeMutableRawPointer?, Int32) -> (count: Int32, error: Int32)
    var path: (Int32, Int32) -> (path: String?, error: Int32)
    var flags: (Int32, Int32) -> UInt32? = { _, _ in nil }
    static let system = Self(list: { pid, buffer, size in
        errno = 0
        let count = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer, size)
        return (count, errno)
    }, path: { pid, fd in
        var info = vnode_fdinfowithpath()
        errno = 0
        let count = proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEPATHINFO, &info, Int32(MemoryLayout<vnode_fdinfowithpath>.size))
        let error = errno
        guard count == MemoryLayout<vnode_fdinfowithpath>.size else { return (nil, error == 0 ? EIO : error) }
        let path = withUnsafePointer(to: &info.pvip.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return (path, 0)
    }, flags: { pid, fd in
        var info = vnode_fdinfo()
        guard proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEINFO, &info, Int32(MemoryLayout<vnode_fdinfo>.size)) == MemoryLayout<vnode_fdinfo>.size else { return nil }
        return info.pfi.fi_openflags
    })
}

struct MigrationProcessInspectionIssue: Codable, Equatable {
    enum Stage: String, Codable { case executable, workingDirectory, descriptors, descriptorPath, descriptorLimit, changingDescriptors }
    let pid: Int32
    let executable: String
    let stage: Stage
    let descriptor: Int32?
    let errorCode: Int32
    var process: String { URL(fileURLWithPath: executable).lastPathComponent }
    var reason: String {
        if errorCode == EPERM || errorCode == EACCES { return L10n.tr("系统拒绝读取进程信息，无法确认是否占用。") }
        if stage == .descriptorLimit { return L10n.tr("进程文件句柄数量超过检查上限。") }
        if stage == .changingDescriptors { return L10n.tr("进程文件列表持续变化，重试后仍无法完整检查。") }
        return L10n.tr("进程信息读取失败，无法确认是否占用。")
    }
    var summary: String {
        L10n.format("%@（PID %@；%@）", process, String(pid), reason)
    }
}

struct MigrationProcessCheckReport: Codable, Equatable {
    var version = 1
    var checkedProcesses = 0
    var conflicts: [MigrationProcessConflict] = []
    var issues: [MigrationProcessInspectionIssue] = []
    var truncated = false
    // Optional for compatibility with previously installed helpers. Never suppresses real conflicts.
    var advisories: [MigrationProcessInspectionIssue]?
    var legacyMessage: String?
    var canProceed: Bool { conflicts.isEmpty && issues.isEmpty && !truncated && legacyMessage == nil }
    var failureMessage: String {
        var sections: [String] = []
        if let legacyMessage { sections.append(legacyMessage) }
        if !conflicts.isEmpty {
            sections.append(L10n.tr("已确认的目录占用：") + "\n" + conflicts.prefix(8).map(\.summary).joined(separator: "\n"))
        }
        if !issues.isEmpty {
            var seen = Set<String>()
            let processes = issues.filter { seen.insert(String($0.pid) + ":" + $0.reason).inserted }
            sections.append(L10n.tr("以下进程检查未完成，尚不能认定它们占用了迁移目录：") + "\n" + processes.prefix(8).map(\.summary).joined(separator: "\n"))
            sections.append(L10n.tr("系统保护可能限制句柄读取。请先保存相关应用中的工作，再重新检查；无需强制关闭系统服务。当前检查没有修改系统权限。"))
        }
        if truncated || conflicts.count > 8 || issues.count > 8 {
            sections.append(L10n.tr("还有其他检查结果，请查看操作日志。"))
        }
        if let advisories, !advisories.isEmpty {
            sections.append(L10n.tr("部分已验证的 Apple 系统服务私有句柄不可读取，作为诊断提示记录；实际目录占用、来源变化及数据校验仍会阻止迁移。") + "\n" + advisories.prefix(8).map(\.summary).joined(separator: "\n"))
        }
        return sections.joined(separator: "\n\n")
    }
    func encodedResponse() throws -> String {
        var value = self
        let encoder = JSONEncoder()
        var data = try encoder.encode(value)
        while data.count > 120 * 1024 {
            value.truncated = true
            if (value.advisories?.count ?? 0) > 0 { value.advisories?.removeLast() }
            else if value.issues.count > 1 { value.issues.removeLast() }
            else if value.conflicts.count > 1 { value.conflicts.removeLast() }
            else { throw MigrationFailure("进程检查返回的数据无效，已停止操作。") }
            data = try encoder.encode(value)
        }
        return "process-report:" + String(decoding: data, as: UTF8.self)
    }
    static func decodeResponse(_ response: String?) throws -> Self {
        do {
        guard let response else { return .init() } // Compatible with old successful helpers.
        guard response.utf8.count <= 128 * 1024 else { throw MigrationFailure("进程检查返回的数据无效，已停止操作。") }
        if response.hasPrefix("process-report:"), response.utf8.count <= 128 * 1024 {
            let value = try JSONDecoder().decode(Self.self, from: Data(response.dropFirst(15).utf8))
            guard value.version == 1, value.checkedProcesses >= 0, value.conflicts.count <= 64, value.issues.count <= 64, (value.advisories?.count ?? 0) <= 64 else {
                throw MigrationFailure("进程检查返回的数据无效，已停止操作。")
            }
            return value
        }
        if response.hasPrefix("busy-json:"), response.utf8.count <= 128 * 1024 {
            let conflicts = try JSONDecoder().decode([MigrationProcessConflict].self, from: Data(response.dropFirst(10).utf8))
            guard !conflicts.isEmpty, conflicts.count <= 64 else { throw MigrationFailure("进程检查返回的数据无效，已停止操作。") }
            return .init(conflicts: conflicts)
        }
        if response.hasPrefix("busy:") {
            return .init(legacyMessage: L10n.format(MigrationProcessPolicy.busyMessageKey, String(response.dropFirst(5))))
        }
        throw MigrationFailure(response)
        } catch is DecodingError { throw MigrationFailure("进程检查返回的数据无效，已停止操作。") }
    }
}

/// A denied descriptor is an unknown result, not an occupied directory or an empty list.
/// Remaining descriptors are inspected so real users of the source are still reported.
enum MigrationOpenFileInspector {
    struct Inspection {
        var blocker: String?
        var issues: [MigrationProcessInspectionIssue] = []
    }
    static func inspect(pid: Int32, executable: String, sourcePath: String, originalPath: String? = nil,
                        api: MigrationDescriptorAPI = .system, readOnlySystemObserver: Bool = false, readOnlyDirectoryRoots: [String] = []) -> Inspection {
        var result = Inspection()
        func issue(_ stage: MigrationProcessInspectionIssue.Stage, code: Int32, descriptor: Int32? = nil) {
            guard !result.issues.contains(where: { $0.stage == stage && $0.errorCode == code }) else { return }
            if result.issues.count < 8 { result.issues.append(.init(pid: pid, executable: executable, stage: stage, descriptor: descriptor, errorCode: code)) }
        }
        let stride = MemoryLayout<proc_fdinfo>.stride
        for attempt in 0..<3 {
            let needed = api.list(pid, nil, 0)
            if needed.count <= 0 {
                if needed.error == ESRCH || (needed.count == 0 && needed.error == 0) { return result }
                issue(.descriptors, code: needed.error == 0 ? EIO : needed.error); return result
            }
            guard Int(needed.count) % stride == 0 else { issue(.descriptors, code: EIO); return result }
            let capacity = Int(needed.count) / stride + 32
            guard capacity <= 16_384 else { issue(.descriptorLimit, code: EOVERFLOW); return result }
            var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
            let listing = descriptors.withUnsafeMutableBytes { api.list(pid, $0.baseAddress, Int32($0.count)) }
            if listing.count <= 0 {
                if listing.error == ESRCH || (listing.count == 0 && listing.error == 0) { return result }
                issue(.descriptors, code: listing.error == 0 ? EIO : listing.error); return result
            }
            guard Int(listing.count) <= capacity * stride, Int(listing.count) % stride == 0 else {
                issue(.descriptors, code: EIO); return result
            }
            if Int(listing.count) == capacity * stride {
                if attempt < 2 { continue }
                issue(.changingDescriptors, code: EAGAIN); return result
            }
            for descriptor in descriptors.prefix(Int(listing.count) / stride) where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                let value = api.path(pid, descriptor.proc_fd)
                guard let path = value.path else {
                    if [ESRCH, EBADF, ENOENT].contains(value.error) { continue }
                    issue(.descriptorPath, code: value.error == 0 ? EIO : value.error, descriptor: descriptor.proc_fd)
                    continue
                }
                if path.isEmpty { issue(.descriptorPath, code: EIO, descriptor: descriptor.proc_fd); continue }
                if MigrationProcessPolicy.workingDirectoryBlocker(executable: executable, directory: path, sourcePath: sourcePath, originalPath: originalPath) != nil {
                    // Only an identified, Apple-signed storage statistics service may retain
                    // read-only handles. A write handle or unreadable flags still blocks.
                    if readOnlySystemObserver || readOnlyDirectoryRoots.contains(path),
                       let flags = api.flags(pid, descriptor.proc_fd), flags & UInt32(FWRITE) == 0 { continue }
                    result.blocker = "file:" + URL(fileURLWithPath: executable).lastPathComponent
                }
            }
            return result
        }
        return result
    }
    static func blocker(pid: Int32, executable: String, sourcePath: String, originalPath: String? = nil) throws -> String? {
        let value = inspect(pid: pid, executable: executable, sourcePath: sourcePath, originalPath: originalPath)
        if let blocker = value.blocker { return blocker }
        if !value.issues.isEmpty { throw MigrationFailure(message: MigrationProcessCheckReport(issues: value.issues).failureMessage) }
        return nil
    }
}

struct MigrationProcessConflict: Codable, Equatable {
    let pid: Int32
    let process: String
    let executable: String
    let application: String?
    let reason: String
    var summary: String {
        if let application {
            return L10n.format("%@（%@，PID %@；%@）", application, process, String(pid), L10n.tr(reason))
        }
        return L10n.format("%@（PID %@；%@）", process, String(pid), L10n.tr(reason))
    }
    /// Follow executable ownership through parent PIDs without reading command arguments.
    static func owner(pid: Int32, executable: String,
                      parent: (Int32) -> (pid: Int32, executable: String)? = parentProcess) -> String? {
        var current = pid, path = executable, visited = Set<Int32>()
        for _ in 0..<12 {
            guard current > 1, visited.insert(current).inserted else { return nil }
            if let range = path.range(of: ".app/Contents/") {
                let url = URL(fileURLWithPath: String(path[..<range.lowerBound]) + ".app")
                let bundle = Bundle(url: url)
                return (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? url.deletingPathExtension().lastPathComponent
            }
            guard let next = parent(current) else { return nil }
            current = next.pid; path = next.executable
        }
        return nil
    }
    private static func parentProcess(_ pid: Int32) -> (pid: Int32, executable: String)? {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size else { return nil }
        let parent = Int32(info.pbi_ppid)
        var buffer = [CChar](repeating: 0, count: 4096)
        guard parent > 1, proc_pidpath(parent, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return (parent, String(cString: buffer))
    }
}

/// Xcode is also distributed with Apple's Mac OS Application Signing certificate.
/// Keep identity checks shared by the main application and its quit helper.
enum MigrationApplicationSignature {
    static let xcodeRequirement = #"identifier "com.apple.dt.Xcode" and (anchor apple or (anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists))"#

    static func isTrustedXcode(at url: URL) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(xcodeRequirement as CFString, [], &requirement) == errSecSuccess,
              SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any],
              fields[kSecCodeInfoTeamIdentifier as String] as? String == "59GAB85EFG" else { return false }
        return true
    }
}


/// Only per-vnode permission denials in these immutable, Apple-signed system agents
/// are diagnostic warnings. Unknown executables, cwd/list failures and real source
/// users still block. This does not grant or bypass any operating-system permission.
enum MigrationSystemProcessPolicy {
    static func isMainDeveloperApplication(_ executable: String, bundleIdentifier: String, xcodePath: String) -> Bool {
        (bundleIdentifier == "com.apple.dt.Xcode" && executable == xcodePath + "/Contents/MacOS/Xcode") ||
        (bundleIdentifier == "com.apple.iphonesimulator" && executable == xcodePath + "/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator")
    }
    static let protectedAgents: Set<String> = [
        "/usr/libexec/UserEventAgent", "/usr/libexec/lsd", "/usr/libexec/nsurlsessiond",
        "/usr/libexec/routined", "/System/Library/Frameworks/QuickLookThumbnailing.framework/Support/com.apple.quicklook.ThumbnailsAgent",
        "/System/Library/PrivateFrameworks/ScreenTimeCore.framework/Versions/A/ScreenTimeAgent",
        "/System/Library/PrivateFrameworks/ScreenTimeCore.framework/Support/ScreenTimeAgent",
        "/usr/libexec/dmd"
    ]
    static let storageObserver = "/System/Library/PrivateFrameworks/StorageManagement.framework/PlugIns/StorageManagementService"
    static func isAdvisory(_ issue: MigrationProcessInspectionIssue, trusted: Bool) -> Bool {
        trusted && protectedAgents.contains(issue.executable) && issue.stage == .descriptorPath && [EPERM, EACCES].contains(issue.errorCode)
    }
    static func isTrustedAppleProcess(pid: Int32) -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary, [], &code) == errSecSuccess,
              let code,
              SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
    static func isDeveloperService(_ path: String, xcodePath: String) -> Bool {
        let base = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/XPCServices/"
        return path == base + "com.apple.CoreSimulator.CoreSimulatorService.xpc/Contents/MacOS/com.apple.CoreSimulator.CoreSimulatorService"
            || path == base + "SimulatorTrampoline.xpc/Contents/MacOS/SimulatorTrampoline"
            || path == xcodePath + "/Contents/Developer/usr/bin/ibtoold"
    }

    static func canNormallyStop(pid: Int32, executable: String, owner: String?, hasActualSourceUse: Bool) -> Bool {
        guard pid > 1, pid != getpid(), hasActualSourceUse,
              !["Maco", "MacoMigrationHelper", "MacoBackgroundAgent", "Codex", "codex"].contains(URL(fileURLWithPath: executable).lastPathComponent),
              owner != "Maco", owner != "Codex" else { return false }
        return !["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/"].contains { executable.hasPrefix($0) }
    }

    static func isCoreSimulatorService(_ path: String) -> Bool {
        path == "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/XPCServices/com.apple.CoreSimulator.CoreSimulatorService.xpc/Contents/MacOS/com.apple.CoreSimulator.CoreSimulatorService"
    }
}
