import Darwin
import Foundation

enum MigrationTransferMethod: String, Codable, CaseIterable, Identifiable {
    case direct, sevenZip
    var id: Self { self }
    var selectionTitle: String { L10n.tr(titleKey) + (self == .sevenZip ? L10n.tr("（推荐）") : "") }
    var titleKey: String { self == .direct ? "直接迁移（低负载）" : "7z 分包压缩传输" }
}
enum MigrationArchiveVolume: Int, Codable, CaseIterable, Identifiable {
    case mib256 = 256, mib512 = 512, gib1 = 1024
    var id: Self { self }
    var title: String { self == .gib1 ? "1 GiB" : "\(rawValue) MiB" }
}

/// tar supplies the macOS metadata envelope; 7z compresses that single stream into split volumes.
/// Neither a tar file nor a compressed staging file is written on the internal disk.
enum MigrationArchiveTransfer {
    private struct NameEncoding: Codable { let version: Int; let prefix: String }
    private static let encodingFile = "archive-name-encoding.json"
    // libarchive consumes physical AppleDouble files as metadata. Preserve their bytes under
    // collision-free, same-length names in the archive, then rename them after extraction.
    private static func encoding(for manifest: MigrationManifest) throws -> NameEncoding? {
        var prefixes = Set<String>(); var hasAppleDouble = false
        try manifest.forEach { path, _ in
            for part in path.split(separator: "/") {
                let prefix = String(part.prefix(2))
                if prefix.utf8.count == 2, prefix.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) { prefixes.insert(prefix) }
                if part.hasPrefix("._") { hasAppleDouble = true }
            }
        }
        guard hasAppleDouble else { return nil }
        for first in "ABCDEFGHIJKLMNOPQRSTUVWXYZ" {
            for second in "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ" {
                let prefix = String(first) + String(second)
                if !prefixes.contains(prefix) { return .init(version: 1, prefix: prefix) }
            }
        }
        throw MigrationFailure("压缩文件名编码发生冲突，请改用直接迁移。")
    }
    private static func restoreEncodedNames(_ record: MigrationRecord, destination: URL, budget: MigrationWorkBudget, check: () throws -> Void) throws {
        let file = record.archiveDirectory.appendingPathComponent(encodingFile)
        var status = stat()
        if lstat(file.path, &status) != 0 {
            if errno == ENOENT { return } // Old archives do not use name encoding.
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard status.st_mode & S_IFMT == S_IFREG, status.st_uid == geteuid(), status.st_size <= 4096 else { throw POSIXError(.EINVAL) }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        let value = try JSONDecoder().decode(NameEncoding.self, from: handle.read(upToCount: 4097) ?? Data())
        let bytes = Array(value.prefix.utf8)
        guard value.version == 1, bytes.count == 2, (65...90).contains(bytes[0]),
              (48...57).contains(bytes[1]) || (65...90).contains(bytes[1]) else { throw POSIXError(.EINVAL) }
        // Use the same persisted baseline, deepest paths first, instead of retaining every rename.
        let manifest = try MigrationManifest.inventory(record.source, record: record, budget: budget, check: check)
        try manifest.forEach(order: .childrenFirst) { relative, _ in
            guard relative != ".", relative.split(separator: "/").last?.hasPrefix("._") == true else { return }
            let encoded = relative.split(separator: "/").map { part in
                part.hasPrefix("._") ? value.prefix + String(part.dropFirst(2)) : String(part)
            }.joined(separator: "/")
            let from = destination.appendingPathComponent(encoded)
            try check(); try budget.check(entry: true)
            let parent = from.deletingLastPathComponent()
            let rootPath = destination.resolvingSymlinksInPath().path
            let parentPath = parent.resolvingSymlinksInPath().path
            guard parentPath == rootPath || parentPath.hasPrefix(rootPath + "/") else { throw POSIXError(.EINVAL) }
            var info = stat()
            guard lstat(parent.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw POSIXError(.EINVAL) }
            let mode = info.st_mode & 0o7777
            guard chmod(parent.path, mode | S_IWUSR | S_IXUSR) == 0 else { throw POSIXError(.EIO) }
            defer { _ = chmod(parent.path, mode) }
            let to = parent.appendingPathComponent("._" + String(from.lastPathComponent.dropFirst(2)))
            try LocalDirectoryOperations().moveWithinVolume(from: from, to: to)
        }
    }

    /// Captures bounded help text; raw tool output is neither persisted nor exposed as a shell program.
    static func runCacheCommand(_ command: MigrationCacheCommand, budget: MigrationWorkBudget, check: @escaping () throws -> Void) throws -> String {
        let process = Process(), pipe = Pipe()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Maco-cache-command-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        var arguments = command.arguments
        if command.isolatesNpmConfig {
            // npm rejects using one file for both config scopes. Use two distinct empty files.
            let user = directory.appendingPathComponent("user.npmrc"), global = directory.appendingPathComponent("global.npmrc")
            try Data().write(to: user); try Data().write(to: global)
            arguments += ["--userconfig=" + user.path, "--globalconfig=" + global.path, "--prefix=" + directory.path]
        }
        process.executableURL = command.executable; process.arguments = arguments; process.environment = command.environment
        process.currentDirectoryURL = directory; process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe; process.standardError = pipe
        let capture = MigrationCommandCapture()
        defer { try? pipe.fileHandleForReading.close(); try? pipe.fileHandleForWriting.close() }
        try check(); try budget.check(); try process.run()
        try? pipe.fileHandleForWriting.close()
        let drained = DispatchGroup(); drained.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { drained.leave() }
            while let data = try? pipe.fileHandleForReading.read(upToCount: 4096), !data.isEmpty { capture.append(data) }
        }
        let monitor = MigrationChildMonitor(processes: [process], budget: budget, check: check, descendants: true)
        defer { monitor.stop() }
        do {
            while process.isRunning {
                try check(); try monitor.checkFailure()
                Thread.sleep(forTimeInterval: 0.05)
            }
            process.waitUntilExit()
            guard drained.wait(timeout: .now() + 2) == .success else { throw MigrationFailure("工具清理命令输出未结束，已停止。") }
            try monitor.checkFailure(); try check()
            guard process.terminationReason == .exit, process.terminationStatus == 0 else {
                throw MigrationFailure(message: L10n.format("工具清理命令执行失败（退出码 %@），未改用目录删除。", String(process.terminationStatus)))
            }
            return capture.text
        } catch { monitor.terminate(); throw error }
    }

    static var tool: URL? {
        Bundle.main.url(forResource: "7zz", withExtension: nil, subdirectory: "Tools")
    }
    /// Exercise the signed, sandbox-inheriting workers on tiny app-owned data before scanning a
    /// user's large directory. This catches missing tools, sandbox access and monitor failures early.
    static func checkComponent(target: MigrationLocation, budget: MigrationWorkBudget, check: @escaping () throws -> Void) throws {
        let manager = FileManager.default
        let temporary = manager.temporaryDirectory.appendingPathComponent("MacoArchiveCheck-" + UUID().uuidString)
        let source = temporary.appendingPathComponent("data")
        try manager.createDirectory(at: source, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: temporary) }
        try Data("Maco archive preflight".utf8).write(to: source.appendingPathComponent("sample"))
        #if MACO_MIGRATION_HELPER
        // A pre-existing quarantine must survive the transfer, rather than being stripped.
        let tagged = source.appendingPathComponent("quarantined-sample.txt")
        try Data("inert metadata fixture".utf8).write(to: tagged)
        let quarantine = Array("0081;00000000;MacoArchiveCheck;".utf8)
        guard quarantine.withUnsafeBytes({ setxattr(tagged.path, "com.apple.quarantine", $0.baseAddress, quarantine.count, 0, 0) }) == 0 else { throw POSIXError(.EIO) }
        #endif
        let appleDouble = Data([0, 5, 22, 7, 0, 2, 0, 0] + Array(repeating: 0, count: 16) + [0, 1, 0, 0, 0, 2, 0, 0, 0, 38, 0, 0, 0, 4, 77, 97, 99, 111])
        try appleDouble.write(to: source.appendingPathComponent("._sample"))
        try manager.createSymbolicLink(atPath: source.appendingPathComponent("link").path, withDestinationPath: "sample")
        let request = MigrationRequest(application: .init(name: "Maco", bundleIdentifier: "archive-check", path: ""),
                                       sourceParent: .init(path: temporary.path, bookmark: nil), directoryName: "data",
                                       targetRoot: target, transferMethod: .sevenZip)
        let record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "check", targetVolumeID: "check", createdAt: Date(), phase: .preparing)
        try manager.createDirectory(at: record.transaction, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: record.transaction) }
        let expected = try MigrationManifest.read(source, budget: budget, check: check)
        _ = try pack(source, record: record, manifest: expected, budget: budget, progress: { _, _ in }, check: check)
        try extract(record, to: record.backup, budget: budget, progress: { _, _ in }, check: check)
        #if MACO_MIGRATION_HELPER
        try preserveSourceQuarantine(source, destination: record.backup, budget: budget, check: check)
        #endif
        do { try expected.verify(record.backup, budget: budget, progress: { _, _ in }, check: check) }
        catch {
            throw MigrationFailure(L10n.tr("压缩组件自检未通过，尚未开始迁移；原始数据保留。") + "\n" + error.localizedDescription)
        }
    }
    static func pack(_ source: URL, record: MigrationRecord, manifest: MigrationManifest, budget: MigrationWorkBudget,
                     tool: URL? = tool, volumeBytes: Int64? = nil, activity: @escaping (MigrationTransferActivity) -> Void = { _ in }, progress: (Int64, Int) -> Void, check: @escaping () throws -> Void) throws -> Int64 {
        guard let tool, FileManager.default.isExecutableFile(atPath: tool.path) else { throw MigrationFailure("7z 压缩组件不可用，请使用完整的 Maco 安装包。") }
        if record.archiveLayoutVersion == 2 {
            var directory = stat()
            if lstat(record.archiveDirectory.path, &directory) == 0 {
                guard directory.st_mode & S_IFMT == S_IFDIR, directory.st_uid == geteuid(),
                      try (record.isResuming == true || FileManager.default.contentsOfDirectory(atPath: record.archiveDirectory.path).isEmpty) else { throw POSIXError(.EEXIST) }
            } else if errno == ENOENT {
                try FileManager.default.createDirectory(at: record.archiveDirectory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            } else { throw POSIXError(.EIO) }
        }
        guard record.archiveDirectory.resolvingSymlinksInPath().path == record.transaction.resolvingSymlinksInPath().appendingPathComponent(record.archiveLayoutVersion == 2 ? "archives" : "").standardizedFileURL.path else { throw POSIXError(.EINVAL) }
        if record.isResuming == true {
            let items = try FileManager.default.contentsOfDirectory(at: record.archiveDirectory, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(record.archiveBase.lastPathComponent + ".") || $0.lastPathComponent == "archive-files.list" || $0.lastPathComponent == encodingFile }
            if !items.isEmpty {
                let retained = record.archiveDirectory.appendingPathComponent("interrupted-archive-" + UUID().uuidString)
                try FileManager.default.createDirectory(at: retained, withIntermediateDirectories: false)
                for item in items { try LocalDirectoryOperations().moveWithinVolume(from: item, to: retained.appendingPathComponent(item.lastPathComponent)) }
            }
        }
        let nameEncoding = try encoding(for: manifest)
        if let nameEncoding {
            try JSONEncoder().encode(nameEncoding).write(to: record.archiveDirectory.appendingPathComponent(encodingFile), options: .atomic)
        }
        let list = record.archiveDirectory.appendingPathComponent("archive-files.list")
        guard FileManager.default.createFile(atPath: list.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw POSIXError(.EIO) }
        let handle = try FileHandle(forWritingTo: list)
        do {
            var data = Data()
            var files = 0
            try manifest.forEach { path, entry in
                try check(); try budget.check(entry: true)
                data.append(contentsOf: (path == "." ? "." : "./" + path).utf8); data.append(0)
                if entry.kind != "directory" { files += 1 }
                progress(0, files)
                if data.count >= 64 * 1024 { try handle.write(contentsOf: data); data.removeAll(keepingCapacity: true) }
            }
            try handle.write(contentsOf: data); try handle.synchronize(); try handle.close()
        } catch { try? handle.close(); throw error }
        let tar = Process(), sevenZip = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        // Use PAX xattrs/ACLs directly rather than copyfile's separate macOS metadata
        // traversal. Verification still requires every recorded resource-fork/xattr byte.
        // Physical AppleDouble files are encoded separately below when present.
        var tarArguments = ["-cf", "-", "--format=pax", "--no-mac-metadata", "--xattrs", "--acls", "--no-recursion"]
        if let nameEncoding {
            // PAX carries xattrs/ACLs without consuming physical ._ files. S leaves link targets verbatim.
            tarArguments += ["-s", ",/\\._,/" + nameEncoding.prefix + ",gS"]
        }
        tar.arguments = tarArguments + ["-C", source.path, "--null", "-T", list.path]
        sevenZip.executableURL = tool
        let partSize = volumeBytes ?? Int64(record.request.archiveVolume.rawValue) * 1024 * 1024
        guard partSize >= 16 * 1024, partSize <= 1024 * 1024 * 1024 else { throw MigrationFailure("压缩分包大小无效。") }
        sevenZip.arguments = ["a", "-t7z", "-siMaco.tar", "-mx=1", "-m0=lzma2", "-md=8m", "-mmt=\(budget.limits.archiveThreads)", "-v\(partSize)b", "-bso0", "-bse2", "-bsp0", "-y", record.archiveBase.path]
        let observer = MigrationArchiveActivityMonitor(record: record, process: sevenZip, partSize: partSize, activity: activity)
        defer { observer.stop() }
        let bytes = try MigrationChildPipeline.run(producer: tar, consumer: sevenZip, budget: budget, check: check) { progress($0, 0) }
        observer.stop()
        let parts = try volumes(record)
        activity(.init(operation: .creatingArchive, name: parts.last?.lastPathComponent, partIndex: parts.count,
            partCount: parts.count, generatedParts: parts.count, finished: true))
        return bytes
    }

    static func extract(_ record: MigrationRecord, to destination: URL, budget: MigrationWorkBudget,
                        tool: URL? = tool, activity: @escaping (MigrationTransferActivity) -> Void = { _ in }, progress: (Int64, Int) -> Void, check: @escaping () throws -> Void) throws {
        guard let tool else { throw MigrationFailure("7z 压缩组件不可用，请使用完整的 Maco 安装包。") }
        let parts = try volumes(record)
        if record.isResuming == true, FileManager.default.fileExists(atPath: destination.path) {
            var status = stat()
            guard lstat(destination.path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR,
                  status.st_uid == geteuid() else { throw POSIXError(.EINVAL) }
            try LocalDirectoryOperations().moveWithinVolume(from: destination, to: record.transaction.appendingPathComponent("interrupted-" + destination.lastPathComponent + "-" + UUID().uuidString))
        }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let sevenZip = Process(), tar = Process()
        sevenZip.executableURL = tool
        sevenZip.arguments = ["x", "-so", "-mmt=\(budget.limits.archiveThreads)", "-bso0", "-bse2", "-bsp0", "-y", parts[0].path, "Maco.tar"]
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        // Never use -P: libarchive's path traversal and symlink-escape protection stays enabled.
        tar.arguments = ["-xpf", "-", "--no-same-owner", "--mac-metadata", "--xattrs", "--acls", "--safe-writes", "-C", destination.path]
        activity(.init(operation: .readingArchive, partCount: parts.count))
        let observer = MigrationArchiveActivityMonitor(record: record, process: sevenZip, parts: parts, activity: activity)
        defer { observer.stop() }
        _ = try MigrationChildPipeline.run(producer: sevenZip, consumer: tar, budget: budget, check: check) { progress($0, 0) }
        observer.stop()
        activity(.init(operation: .readingArchive, partCount: parts.count, finished: true))
        try restoreEncodedNames(record, destination: destination, budget: budget, check: check)
    }

    /// Remove only generated archive artifacts after rollback has restored the original directory.
    @discardableResult static func cleanupFailed(_ record: MigrationRecord, check: () throws -> Void = {}) throws -> Int64 {
        guard record.phase == .rolledBack, !record.originalRemoved else { throw MigrationFailure("仅可清理已安全回滚任务的压缩文件。") }
        let root = record.archiveDirectory
        var rootInfo = stat()
        if lstat(root.path, &rootInfo) != 0 { if errno == ENOENT { return 0 }; throw POSIXError(.EIO) }
        guard rootInfo.st_mode & S_IFMT == S_IFDIR, rootInfo.st_uid == geteuid(),
              root.resolvingSymlinksInPath().path == record.transaction.resolvingSymlinksInPath().appendingPathComponent(record.archiveLayoutVersion == 2 ? "archives" : "").standardizedFileURL.path else { throw POSIXError(.EINVAL) }
        var removed: Int64 = 0
        func clean(_ directory: URL) throws {
            for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                try check()
                let name = url.lastPathComponent
                var info = stat()
                guard lstat(url.path, &info) == 0, info.st_uid == geteuid(), info.st_dev == rootInfo.st_dev else { throw POSIXError(.EINVAL) }
                if name.hasPrefix("interrupted-archive-"), UUID(uuidString: String(name.dropFirst("interrupted-archive-".count))) != nil {
                    guard info.st_mode & S_IFMT == S_IFDIR else { throw POSIXError(.EINVAL) }
                    try clean(url)
                    if try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty { try FileManager.default.removeItem(at: url) }
                    continue
                }
                let part = name.hasPrefix("transfer.7z.") ? String(name.dropFirst("transfer.7z.".count)) : ""
                let allowed = ["archive-files.list", encodingFile].contains(name) ||
                    (part.count >= 3 && part.utf8.allSatisfy { (48...57).contains($0) } && Int(part).map { $0 > 0 } == true)
                guard allowed else { continue }
                guard info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
                try FileManager.default.removeItem(at: url); removed += 1
            }
        }
        try clean(root)
        if record.archiveLayoutVersion == 2, try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty {
            try FileManager.default.removeItem(at: root)
        }
        return removed
    }

    static func volumes(_ record: MigrationRecord) throws -> [URL] {
        let prefix = record.archiveBase.lastPathComponent + "."
        let files = try FileManager.default.contentsOfDirectory(at: record.archiveDirectory, includingPropertiesForKeys: nil)
        let parts = files.filter { $0.lastPathComponent.hasPrefix(prefix) }.sorted { (Int($0.pathExtension) ?? -1) < (Int($1.pathExtension) ?? -1) }
        guard !parts.isEmpty else { throw MigrationFailure("压缩分包缺失或不连续，原始数据保留。") }
        for (index, part) in parts.enumerated() {
            let suffix = String(format: "%03d", index + 1)
            let attributes = try FileManager.default.attributesOfItem(atPath: part.path)
            guard part.lastPathComponent == prefix + suffix, attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.size] as? NSNumber)?.int64Value ?? 0 > 0 else { throw MigrationFailure("压缩分包缺失或不连续，原始数据保留。") }
        }
        return parts
    }

    /// libarchive rewrites quarantine provenance on extraction. Restore ONLY attributes already
    /// present on the source, byte-for-byte; never remove quarantine or alter any source file.
    static func preserveSourceQuarantine(_ source: URL, destination: URL, manifest provided: MigrationManifest? = nil, budget: MigrationWorkBudget, check: () throws -> Void) throws {
        let manifest = try provided ?? MigrationManifest.read(source, hashContents: false, budget: budget, check: check)
        try manifest.forEach { relative, _ in
            try check(); try budget.check(entry: true)
            let from = relative == "." ? source : source.appendingPathComponent(relative)
            let to = relative == "." ? destination : destination.appendingPathComponent(relative)
            let size = getxattr(from.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW)
            if size < 0, errno == ENOATTR { return }
            guard size >= 0, size <= 64 * 1024 else { throw MigrationFailure("文件属性在校验过程中发生变化。") }
            var value = Data(count: size)
            guard value.withUnsafeMutableBytes({ getxattr(from.path, "com.apple.quarantine", $0.baseAddress, size, 0, XATTR_NOFOLLOW) }) == size,
                  value.withUnsafeBytes({ setxattr(to.path, "com.apple.quarantine", $0.baseAddress, size, 0, XATTR_NOFOLLOW) }) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }
}

/// Supervises only children created by this pipeline, never user applications. Bounded pipes apply
/// backpressure to tar/7z; the parent relays at most 1 MiB per read under its I/O budget.
private enum MigrationChildPipeline {
    static func run(producer: Process, consumer: Process, budget: MigrationWorkBudget,
                    check: @escaping () throws -> Void, progress: (Int64) -> Void) throws -> Int64 {
        let input = Pipe(), output = Pipe()
        let diagnostics = MigrationChildDiagnostics()
        producer.standardInput = FileHandle.nullDevice; producer.standardOutput = input
        consumer.standardInput = output; consumer.standardOutput = FileHandle.nullDevice
        let errors = [diagnostics.attach(to: producer), diagnostics.attach(to: consumer)]
        defer { for pipe in errors { pipe.fileHandleForReading.readabilityHandler = nil; try? pipe.fileHandleForReading.close() } }
        _ = fcntl(output.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try consumer.run(); try producer.run() }
        catch { if consumer.isRunning { consumer.terminate() }; throw error }
        let monitor = MigrationChildMonitor(processes: [producer, consumer], budget: budget, check: check)
        defer { monitor.stop() }
        var transferred: Int64 = 0
        do {
            while true {
                try check(); try monitor.checkFailure(); try budget.check()
                let count: Int = try autoreleasepool {
                    guard let data = try input.fileHandleForReading.read(upToCount: 1024 * 1024), !data.isEmpty else { return 0 }
                    try budget.check(bytes: data.count); try monitor.checkFailure()
                    try output.fileHandleForWriting.write(contentsOf: data)
                    transferred += Int64(data.count); progress(transferred)
                    return data.count
                }
                if count == 0 { break }
            }
            try output.fileHandleForWriting.close()
            while producer.isRunning || consumer.isRunning { try check(); try monitor.checkFailure(); Thread.sleep(forTimeInterval: 0.05) }
            producer.waitUntilExit(); consumer.waitUntilExit()
            try monitor.checkFailure()
            guard producer.terminationStatus == 0, consumer.terminationStatus == 0 else { throw MigrationFailure(message: L10n.format("7z 打包或解包失败：%@", diagnostics.text)) }
            return transferred
        } catch {
            monitor.terminate()
            try? output.fileHandleForWriting.close(); try? input.fileHandleForReading.close()
            throw error
        }
    }
}

private final class MigrationChildDiagnostics {
    private let lock = NSLock()
    private var tail = Data()
    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: tail, as: UTF8.self) }
    func attach(to process: Process) -> Pipe {
        let pipe = Pipe(); process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self, let data = try? handle.read(upToCount: 4096), !data.isEmpty else {
                // EOF remains readable. Disable the handler so it cannot spin and consume a core.
                handle.readabilityHandler = nil
                return
            }
            self.lock.lock(); self.tail.append(data)
            if self.tail.count > 4096 { self.tail = self.tail.suffix(4096) }
            self.lock.unlock()
        }
        return pipe
    }
}

private final class MigrationChildMonitor {
    private let processes: [Process]
    private let budget: MigrationWorkBudget
    private let cancellation: () throws -> Void
    private let timer: DispatchSourceTimer
    private let queue = DispatchQueue(label: "Maco.archive.resources", qos: .utility)
    private let lock = NSLock()
    private var failure: Error?
    private var paused = false
    private var pressureSince: Double?
    private var failureTime: Double?
    private var cpuThrottle = MigrationCPUThrottle()
    private var childCPU: [Int32: Double] = [:]
    private var failedResourceChecks: [Int32: Int] = [:]
    private let watchesDescendants: Bool
    private var descendants: [Int32: (UInt64, UInt64)] = [:]
    init(processes: [Process], budget: MigrationWorkBudget, check: @escaping () throws -> Void, descendants: Bool = false) {
        watchesDescendants = descendants
        self.processes = processes; self.budget = budget; cancellation = check
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
    }
    func stop() { timer.cancel(); queue.sync { self.suspend(false) } }
    func checkFailure() throws { lock.lock(); let error = failure; lock.unlock(); if let error { throw error } }
    func terminate() {
        queue.sync {
            self.suspend(false)
            for process in self.processes where process.isRunning { process.terminate() }
            self.signalDescendants(SIGTERM)
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while processes.contains(where: \.isRunning), ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.05) }
        // These are our tar/7z workers with no user documents. No user application is force-quit.
        for process in processes where process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
        queue.sync { self.signalDescendants(SIGKILL) }
    }
    private func identity(_ pid: Int32, parent: Int32? = nil) -> (UInt64, UInt64)? {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size,
              info.pbi_uid == geteuid(), parent == nil || info.pbi_ppid == UInt32(parent!) else { return nil }
        return (info.pbi_start_tvsec, info.pbi_start_tvusec)
    }
    private func isOwnedDescendant(_ pid: Int32) -> Bool {
        guard let expected = descendants[pid], let value = identity(pid) else { return false }
        return expected.0 == value.0 && expected.1 == value.1
    }
    private func signalDescendants(_ signal: Int32) {
        for pid in descendants.keys where isOwnedDescendant(pid) { _ = kill(pid, signal) }
    }
    private func refreshDescendants() throws {
        guard watchesDescendants else { return }
        for pid in Array(descendants.keys) where !isOwnedDescendant(pid) { descendants.removeValue(forKey: pid) }
        var pending = processes.filter(\.isRunning).map(\.processIdentifier) + Array(descendants.keys)
        var visited = Set<Int32>()
        while let parent = pending.popLast() {
            guard visited.insert(parent).inserted else { continue }
            var children = [Int32](repeating: 0, count: 65)
            let count = children.withUnsafeMutableBytes { proc_listchildpids(parent, $0.baseAddress, Int32($0.count)) }
            guard count < 65 * MemoryLayout<Int32>.size else { throw MigrationFailure("工具清理子进程过多，已安全停止。") }
            for pid in children.prefix(max(0, Int(count) / MemoryLayout<Int32>.size)) where pid > 0 {
                if let birth = identity(pid, parent: parent) { descendants[pid] = birth; pending.append(pid) }
            }
            guard descendants.count <= 64 else { throw MigrationFailure("工具清理子进程过多，已安全停止。") }
        }
    }
    private func suspend(_ value: Bool) {
        guard value != paused || value else { return }; paused = value
        for process in processes where process.isRunning { _ = kill(process.processIdentifier, value ? SIGSTOP : SIGCONT) }
        signalDescendants(value ? SIGSTOP : SIGCONT)
    }
    private func tick() {
        do {
            try refreshDescendants()
            if budget.control?.isPaused == true {
                suspend(true); cpuThrottle.reset(); pressureSince = nil
                return
            }
            try cancellation()
            let parent = try budget.resourceSample()
            var memory = parent.memoryBytes
            for process in processes where process.isRunning {
                var info = proc_taskinfo()
                let count = proc_pidinfo(process.processIdentifier, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size))
                if count == MemoryLayout<proc_taskinfo>.size {
                    failedResourceChecks[process.processIdentifier] = 0
                    childCPU[process.processIdentifier] = try MigrationWorkBudget.processCPUSeconds(info)
                    memory += info.pti_resident_size
                } else {
                    let failures = (failedResourceChecks[process.processIdentifier] ?? 0) + 1
                    failedResourceChecks[process.processIdentifier] = failures
                    if failures >= 3, process.isRunning {
                        throw MigrationFailure("无法监控压缩工作进程的资源，已停止迁移。")
                    }
                }
            }
            for pid in descendants.keys where isOwnedDescendant(pid) {
                var info = proc_taskinfo()
                guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size)) == MemoryLayout<proc_taskinfo>.size else { continue }
                childCPU[pid] = try MigrationWorkBudget.processCPUSeconds(info)
                memory += info.pti_resident_size
            }
            // Only owned worker CPU is controllable by SIGSTOP. Parent/UI CPU must not
            // keep those workers suspended while they themselves consume no CPU.
            let cpu = childCPU.values.reduce(0, +)
            guard memory < budget.effectiveLimits(for: parent).memoryBytes else { throw MigrationFailure("迁移内存达到安全上限，已停止并保留有效数据。请关闭其他窗口后重试。") }
            guard !parent.critical, !budget.hasCriticalMemoryPressure else { throw MigrationFailure("系统内存或温度压力过高，迁移已安全停止。") }
            let time = ProcessInfo.processInfo.systemUptime
            let busy = parent.underPressure
            if busy {
                if pressureSince == nil { pressureSince = time; budget.waiting(true) }
            } else if pressureSince != nil { pressureSince = nil; budget.waiting(false) }
            let delay = cpuThrottle.update(wall: time, cpu: cpu,
                                           fraction: budget.effectiveLimits(for: parent).cpuFraction,
                                           ignoringCPU: paused)
            suspend(busy || delay > 0)

        } catch {
            lock.lock(); if failure == nil { failure = error }; lock.unlock()
            suspend(false)
            for process in processes where process.isRunning { process.terminate() }
            signalDescendants(SIGTERM)
            if failureTime == nil { failureTime = ProcessInfo.processInfo.systemUptime }
            if ProcessInfo.processInfo.systemUptime - (failureTime ?? 0) > 2 {
                for process in processes where process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
                signalDescendants(SIGKILL)
            }
        }
    }
}

private final class MigrationCommandCapture {
    private let lock = NSLock()
    private var data = Data()
    func append(_ chunk: Data) { lock.lock(); defer { lock.unlock() }; if data.count < 32768 { data.append(chunk.prefix(32768 - data.count)) } }
    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}

/// Read-only, bounded telemetry for our own 7z child. Tar's uncompressed pipe bytes
/// cannot identify a compressed volume, so never derive a part number from them.
final class MigrationArchiveActivityMonitor {
    private let record: MigrationRecord
    private let process: Process
    private let partSize: Int64?
    private struct Identity: Hashable { let device: UInt32; let inode: UInt64 }
    private let parts: [Identity: (path: String, index: Int)]
    private let totalParts: Int
    private let activity: (MigrationTransferActivity) -> Void
    private let queue = DispatchQueue(label: "Maco.archive.activity", qos: .utility)
    private let timer: DispatchSourceTimer
    private var currentPart = 1
    private var offsets: [String: Int64] = [:]
    init(record: MigrationRecord, process: Process, partSize: Int64? = nil, parts: [URL] = [],
         activity: @escaping (MigrationTransferActivity) -> Void) {
        self.record = record; self.process = process; self.partSize = partSize
        var identities: [Identity: (path: String, index: Int)] = [:]
        for (index, url) in parts.enumerated() {
            var info = stat()
            if lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG {
                identities[.init(device: UInt32(bitPattern: info.st_dev), inode: UInt64(info.st_ino))] = (url.path, index + 1)
            }
        }
        self.parts = identities; totalParts = parts.count
        self.activity = activity
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.resume()
    }
    func stop() { timer.cancel(); queue.sync {} }
    private func sample() {
        guard process.isRunning else { return }
        if let partSize {
            func path(_ index: Int) -> String { record.archiveBase.path + "." + String(format: "%03d", index) }
            var info = stat()
            // At most 256 new entries per sample; no recursive scans or retained-archive reads.
            for _ in 0..<256 {
                guard lstat(path(currentPart + 1), &info) == 0,
                      info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid() else { break }
                currentPart += 1
            }
            guard lstat(path(currentPart), &info) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid() else { return }
            activity(.init(operation: .creatingArchive, name: URL(fileURLWithPath: path(currentPart)).lastPathComponent,
                partIndex: currentPart, generatedParts: currentPart, bytes: Int64(info.st_size), totalBytes: partSize))
        } else {
            let pid = process.processIdentifier
            var identity = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &identity, Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size,
                  identity.pbi_ppid == UInt32(getpid()), identity.pbi_uid == geteuid() else { return }
            var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: 256)
            let size = descriptors.count * MemoryLayout<proc_fdinfo>.stride
            let bytes = descriptors.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32(size)) }
            guard bytes > 0, bytes < size else { return }
            var observed: [(path: String, index: Int, offset: Int64, size: Int64)] = []
            for fd in descriptors.prefix(Int(bytes) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                var info = vnode_fdinfo()
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEINFO, &info,
                    Int32(MemoryLayout<vnode_fdinfo>.size)) == MemoryLayout<vnode_fdinfo>.size else { continue }
                // Inode + device matches the validated part even through /var aliases,
                // Unicode normalization or case-insensitive volume path spellings.
                let identity = Identity(device: info.pvi.vi_stat.vst_dev, inode: info.pvi.vi_stat.vst_ino)
                guard let part = parts[identity], info.pvi.vi_stat.vst_mode & S_IFMT == S_IFREG else { continue }
                observed.append((part.path, part.index, max(0, Int64(info.pfi.fi_offset)), Int64(info.pvi.vi_stat.vst_size)))
            }
            let changed = observed.filter { offsets[$0.path] != $0.offset }
            for item in observed { offsets[item.path] = item.offset }
            guard let item = changed.max(by: { $0.index < $1.index }) else { return }
            activity(.init(operation: .readingArchive, name: URL(fileURLWithPath: item.path).lastPathComponent,
                partIndex: item.index, partCount: totalParts, bytes: item.offset, totalBytes: item.size))
        }
    }
}
