import CryptoKit
import Darwin
import Foundation

/// A bounded baseline. Verification streams entries against it instead of allocating a second tree.
struct MigrationManifest: Equatable {
    struct Entry: Equatable, Codable {
        let kind: String
        let bytes: Int64
        let permissions: Int
        let content: String
        let attributes: [String: String]
    }
    struct Measurement {
        var bytes: Int64 = 0
        var fileCount = 0
        var ignoredMetadataCount = 0
        var allocatedBytes: Int64 = 0
    }
    let index: MigrationManifestIndex
    var preservesSymbolicLinks: Bool { index.info.links }
    var bytes: Int64 { index.info.bytes }
    var fileCount: Int { index.info.files }
    var entryCount: Int { index.info.count }
    func entry(_ path: String) throws -> Entry? { try index.entry(path) }
    func forEach(kind: String? = nil, order: MigrationManifestIndex.Order = .path,
                 _ body: (String, Entry) throws -> Void) throws {
        let cursor = try index.cursor(kind: kind, order: order)
        while let (path, entry) = try cursor.next() { try autoreleasepool { try body(path, entry) } }
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.preservesSymbolicLinks == rhs.preservesSymbolicLinks, lhs.entryCount == rhs.entryCount else { return false }
        do {
            var equal = true
            try lhs.forEach { path, entry in if try rhs.entry(path) != entry { equal = false } }
            return equal
        } catch { return false }
    }
    static func read(_ root: URL, hashContents: Bool = true, preserveSymbolicLinks: Bool = false,
                     indexDirectory: URL? = nil, recordID: UUID? = nil,
                     budget: MigrationWorkBudget? = nil, progress: (Int64, Int) -> Void = { _, _ in },
                     check: () throws -> Void = {}) throws -> MigrationManifest {
        let index = try MigrationManifestIndex(directory: indexDirectory, root: root, links: preserveSymbolicLinks, full: hashContents, recordID: recordID)
        _ = try walk(root, hashContents: hashContents, preserveSymbolicLinks: preserveSymbolicLinks, budget: budget, progress: progress, check: check) { relative, entry in
            try index.append(relative, entry, rowBudget: budget?.limits.manifestBytes ?? 512 * 1024 * 1024)
        }
        try index.finish()
        MigrationLog.shared.write("manifest.index_completed", fields: ["entries": index.info.count, "bytes": index.info.bytes, "cacheBytes": 8 * 1024 * 1024, "path": index.url.path])
        return .init(index: index)
    }
    static func indexDirectory(_ record: MigrationRecord) -> URL { record.transaction.appendingPathComponent("manifests", isDirectory: true) }
    static func baseline(_ root: URL, record: MigrationRecord, budget: MigrationWorkBudget,
                         progress: (Int64, Int) -> Void, check: () throws -> Void) throws -> Self {
        if record.isResuming == true, let existing = try reusable(record), existing.index.info.root == root.path {
            try existing.verify(root, budget: budget, progress: progress, check: check)
            MigrationLog.shared.write("manifest.index_reused", fields: ["id": record.id.uuidString, "entries": existing.entryCount])
            return existing
        }
        let value = try read(root, preserveSymbolicLinks: record.request.profile.preservesToolLinks,
            indexDirectory: indexDirectory(record), recordID: record.id, budget: budget, progress: progress, check: check)
        let marker = indexDirectory(record).appendingPathComponent("current.json")
        guard marker.resolvingSymlinksInPath().path == marker.path else { throw POSIXError(.EINVAL) }
        try JSONEncoder().encode(value.index.reference()).write(to: marker, options: .atomic)
        try MigrationDurability.synchronize(marker)
        try MigrationDurability.synchronize(indexDirectory(record), directory: true)
        return value
    }
    static func open(_ reference: MigrationManifestIndex.Reference, record: MigrationRecord) throws -> Self {
        let file = URL(fileURLWithPath: reference.path)
        guard reference.info.recordID == record.id, reference.info.full,
              reference.info.links == record.request.profile.preservesToolLinks,
              file.deletingLastPathComponent().path == indexDirectory(record).path,
              MigrationVerificationRole.allRoots(record).contains(reference.info.root) else { throw POSIXError(.EINVAL) }
        return .init(index: try MigrationManifestIndex(reference: reference))
    }
    static func reusable(_ record: MigrationRecord) throws -> Self? {
        let marker = indexDirectory(record).appendingPathComponent("current.json")
        let fd = Darwin.open(marker.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { if errno == ENOENT { return nil }; throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true); defer { try? handle.close() }
        var status = stat()
        guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_uid == geteuid(), status.st_size <= 32768,
              let data = try handle.read(upToCount: 32769) else { throw POSIXError(.EINVAL) }
        return try open(JSONDecoder().decode(MigrationManifestIndex.Reference.self, from: data), record: record)
    }
    static func inventory(_ root: URL, record: MigrationRecord, budget: MigrationWorkBudget, check: () throws -> Void) throws -> Self {
        if let baseline = try reusable(record) { return baseline }
        // Legacy/interrupted tasks without a sealed baseline retain a bounded metadata fallback.
        return try read(root, hashContents: false, preserveSymbolicLinks: record.request.profile.preservesToolLinks,
            indexDirectory: indexDirectory(record), recordID: record.id, budget: budget, check: check)
    }

    static func measure(_ root: URL, requireReadableFiles: Bool = false, budget: MigrationWorkBudget, progress: (Int64, Int) -> Void, check: () throws -> Void) throws -> Measurement {
        // Descriptor-relative traversal avoids URL/manifest/xattr work per file.
        // Discovery uses metadata only; migration preflight also opens regular files.
        // Directory streams bound memory even for huge flat caches; links are never traversed.
        var result = Measurement()
        var rootStat = stat()
        guard lstat(root.path, &rootStat) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var lastProgress = -Double.infinity
        func visit(_ item: stat, name: String, parent: Int32, depth: Int) throws {
            try check(); try budget.check(entry: true)
            guard depth < 128, item.st_dev == rootStat.st_dev, item.st_uid == geteuid() else {
                throw MigrationFailure("目录层级、挂载磁盘或文件所有者不符合安全统计要求。")
            }
            let type = item.st_mode & S_IFMT
            if name == ".DS_Store", depth > 0, type == S_IFREG { result.ignoredMetadataCount += 1; return }
            // Runtime pipes/sockets are measured as zero-byte entries; migration rejects them
            // after the application has quit, matching the existing preflight contract.
            result.allocatedBytes += Int64(item.st_blocks) * 512
            if type == S_IFREG {
                if requireReadableFiles {
                    let descriptor = try budget.performIO { openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
                    guard descriptor >= 0 else {
                        let code = errno
                        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                        if parent != AT_FDCWD { _ = fcntl(parent, F_GETPATH, &pathBuffer) }
                        let parentPath = String(cString: pathBuffer)
                        let path = parent == AT_FDCWD ? name : URL(fileURLWithPath: parentPath).appendingPathComponent(name).path
                        MigrationLog.shared.write("preflight.unreadable", fields: ["path": path, "errno": code])
                        throw MigrationFailure("迁移前读取检查失败：\(path)（\(String(cString: strerror(code)))）。请在系统设置的“隐私与安全性 → 完全磁盘访问权限”中检查 Maco 的权限，并退出相关开发工具后重新检查。目录授权不能覆盖系统隐私限制；原始数据未移动。")
                    }
                    defer { close(descriptor) }
                    var opened = stat()
                    guard fstat(descriptor, &opened) == 0, opened.st_dev == item.st_dev, opened.st_ino == item.st_ino else {
                        throw MigrationFailure("文件在读取检查时发生变化，请停止相关任务后重试。")
                    }
                }
                result.bytes += Int64(item.st_size)
            }
            if type != S_IFDIR { result.fileCount += 1 }
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastProgress >= 0.1 { progress(result.bytes, result.fileCount); lastProgress = now }
            guard type == S_IFDIR else { return }
            let fd = try budget.performIO { openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            var opened = stat()
            guard fstat(fd, &opened) == 0, opened.st_dev == item.st_dev, opened.st_ino == item.st_ino,
                  let directory = fdopendir(fd) else { close(fd); throw POSIXError(.EIO) }
            defer { closedir(directory) }
            while true {
                errno = 0
                guard let next = readdir(directory) else {
                    if errno != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    break
                }
                let child = withUnsafePointer(to: &next.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
                }
                if child == "." || child == ".." { continue }
                var status = stat()
                guard fstatat(fd, child, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                try visit(status, name: child, parent: fd, depth: depth + 1)
            }
        }
        try visit(rootStat, name: root.path, parent: AT_FDCWD, depth: 0)
        progress(result.bytes, result.fileCount)
        return result
    }

    func verify(_ root: URL, budget: MigrationWorkBudget, followRootLink: Bool = false, progress: (Int64, Int) -> Void, check: () throws -> Void) throws {
        var count = 0
        _ = try Self.walk(root, hashContents: true, preserveSymbolicLinks: preservesSymbolicLinks, followRootLink: followRootLink, budget: budget, progress: progress, check: check) { relative, entry in
            guard try self.entry(relative) == entry else {
                let expected = try self.entry(relative)
                var differences: [String] = []
                if expected?.kind != entry.kind { differences.append("type") }
                if expected?.bytes != entry.bytes { differences.append("size") }
                if expected?.permissions != entry.permissions { differences.append("mode") }
                if expected?.content != entry.content { differences.append("content") }
                let names = Set(expected?.attributes.keys.map { $0 } ?? []).union(entry.attributes.keys)
                differences += names.filter { expected?.attributes[$0] != entry.attributes[$0] }.sorted()
                throw MigrationFailure(L10n.tr("内容或文件属性校验失败，迁移不会替换原始数据。") + "\n" + relative + ": " + differences.joined(separator: ", "))
            }
            count += 1
        }
        if count != entryCount {
            var missing: [String] = []
            try forEach { relative, _ in
                try check()
                let url = relative == "." ? root : root.appendingPathComponent(relative)
                var status = stat()
                if missing.count < 8, lstat(url.path, &status) != 0, errno == ENOENT { missing.append(relative) }
            }
            throw MigrationFailure(L10n.tr("内容或文件属性校验失败，迁移不会替换原始数据。") + "\n" +
                L10n.format("预期 %d 个条目，实际 %d 个条目。缺失路径（最多 8 项）：%@", entryCount, count, missing.sorted().joined(separator: "\n")))
        }
    }

    /// A cleanup interrupted by reboot has a subset of the verified original left.
    func verifyRemainingOriginal(_ root: URL, budget: MigrationWorkBudget, progress: (Int64, Int) -> Void, check: () throws -> Void) throws {
        _ = try Self.walk(root, hashContents: true, preserveSymbolicLinks: preservesSymbolicLinks, budget: budget, progress: progress, check: check) { relative, entry in
            guard let expected = try self.entry(relative), expected.kind == entry.kind,
                  expected.bytes == entry.bytes, expected.content == entry.content, expected.attributes == entry.attributes,
                  (expected.permissions == entry.permissions || (entry.kind == "directory" && entry.permissions == expected.permissions | Int(S_IWUSR | S_IXUSR))) else {
                throw MigrationFailure("剩余原件与已验证备份不一致，已停止清理；所有副本保留。")
            }
        }
    }

    // Only Finder's regenerable metadata is ignored. Application indexes, resource forks, .localized,
    // and AppleDouble ._* files remain normal data and are copied and verified.
    static func isIgnoredMetadata(_ relative: String, mode: mode_t) -> Bool {
        relative != "." && relative.split(separator: "/").last == ".DS_Store" && (mode & S_IFMT) == S_IFREG
    }

    private static func walk(_ root: URL, hashContents: Bool, preserveSymbolicLinks: Bool, followRootLink: Bool = false,
                             budget: MigrationWorkBudget?, progress: (Int64, Int) -> Void, check: () throws -> Void,
                             visit: (String, Entry) throws -> Void) throws -> Measurement {
        var rootStat = stat()
        try fileOperation(root, operation: "读取文件属性", budget: budget) {
            let result = followRootLink ? stat(root.path, &rootStat) : lstat(root.path, &rootStat)
            guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        var measured = Measurement()
        var processedBytes: Int64 = 0
        func descend(_ relative: String, _ url: URL, depth: Int) throws {
            try check(); try budget?.check(entry: true)
            guard depth < 128 else { throw MigrationFailure("目录层级过深，已停止迁移。") }
            let kind: String? = try autoreleasepool {
                var status = stat()
                try fileOperation(url, operation: "读取文件属性", budget: budget) {
                    let result = relative == "." && followRootLink ? stat(url.path, &status) : lstat(url.path, &status)
                    guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                }
                guard status.st_dev == rootStat.st_dev else {
                    throw MigrationFailure("目录包含其他挂载磁盘，不能作为单个数据目录迁移。")
                }
                if isIgnoredMetadata(relative, mode: status.st_mode) { measured.ignoredMetadataCount += 1; return nil }
                guard status.st_uid == geteuid() else { throw MigrationFailure("目录包含不属于当前用户的文件，通用迁移无法安全处理。") }
                let entry = try readEntry(url, root: root, status: status, hashContents: hashContents, preserveSymbolicLinks: preserveSymbolicLinks, budget: budget, check: check) { bytes in
                    processedBytes += Int64(bytes)
                    progress(processedBytes, measured.fileCount)
                }
                try visit(relative, entry)
                measured.bytes += entry.bytes
                measured.allocatedBytes += Int64(status.st_blocks) * 512
                if entry.kind != "directory" { measured.fileCount += 1 }
                if !hashContents { processedBytes += entry.bytes }
                progress(processedBytes, measured.fileCount)
                return entry.kind
            }
            guard kind == "directory" else { return }
            let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | (relative == "." && followRootLink ? 0 : O_NOFOLLOW)
            let fd = try fileOperation(url, operation: "读取目录", budget: budget) {
                let descriptor = Darwin.open(url.path, flags)
                guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                return descriptor
            }
            guard let directory = fdopendir(fd) else { close(fd); throw POSIXError(.EIO) }
            defer { closedir(directory) }
            while true {
                let next = try fileOperation(url, operation: "读取目录", budget: budget) {
                    errno = 0
                    let entry = readdir(directory)
                    if entry == nil, errno != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    return entry
                }
                guard let next else { break }
                let name = withUnsafePointer(to: &next.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
                }
                if name == "." || name == ".." { continue }
                try descend(relative == "." ? name : relative + "/" + name, url.appending(path: name, directoryHint: .notDirectory), depth: depth + 1)
            }
        }
        try descend(".", root, depth: 0)
        return measured
    }

    static func fileOperation<T>(_ url: URL, operation: String, budget: MigrationWorkBudget? = nil, _ body: () throws -> T) throws -> T {
        while true {
            try budget?.check()
            do { return try body() }
            catch is CancellationError { throw CancellationError() }
            catch let error as MigrationFailure { throw error }
            catch {
                let value = error as NSError
                let underlying = value.userInfo[NSUnderlyingErrorKey] as? NSError
                let denied = (value.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(value.code)) ||
                    (value.domain == NSCocoaErrorDomain && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(value.code)) ||
                    (underlying?.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(underlying?.code ?? 0))
                if denied, let budget, try budget.waitForSessionUnlock() > 0 { continue }
                MigrationLog.shared.write("manifest.access_failed", fields: ["path": url.path, "operation": operation, "domain": value.domain, "code": value.code, "message": value.localizedDescription])
                throw MigrationFailure(L10n.format("无法%@：%@\n原因：%@。原始数据保留。", L10n.tr(operation), url.path, value.localizedDescription))
            }
        }
    }

    private static func attributeFailure(_ url: URL, name: String, call: String, code: Int32) -> MigrationFailure {
        MigrationLog.shared.write("manifest.attribute_failed", fields: ["path": url.path, "attribute": name, "operation": call, "errno": code])
        return MigrationFailure(L10n.format("读取扩展属性失败：%@\n属性：%@（%@，errno=%d）。原始数据保留。", url.path, name, String(cString: strerror(code)), Int(code)))
    }

    private static func readEntry(_ url: URL, root: URL, status: stat, hashContents: Bool, preserveSymbolicLinks: Bool,
                                  budget: MigrationWorkBudget?, check: () throws -> Void, bytesRead: (Int) -> Void) throws -> Entry {
        let type = status.st_mode & S_IFMT
        if hashContents, type != S_IFLNK {
            let cloud = try fileOperation(url, operation: "读取文件位置元数据", budget: budget) { try url.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem }
            if cloud == true { throw MigrationFailure("云盘数据需要使用应用专属迁移方式。") }
        }
        let kind: String, content: String, bytes: Int64
        switch type {
        case S_IFDIR: kind = "directory"; content = ""; bytes = 0
        case S_IFREG:
            kind = "file"; bytes = Int64(status.st_size)
            content = hashContents ? try fileOperation(url, operation: "读取文件内容") { try digest(url, budget: budget, check: check, bytesRead: bytesRead) } : ""
        case S_IFLNK:
            kind = "link"; bytes = 0
            content = try fileOperation(url, operation: "读取符号链接", budget: budget) { try FileManager.default.destinationOfSymbolicLink(atPath: url.path) }
            if hashContents && !preserveSymbolicLinks {
                guard let base = realpath(root.path, nil) else { throw POSIXError(.ENOENT) }
                defer { free(base) }
                guard let target = realpath(url.path, nil) else { throw POSIXError(.ENOENT) }
                defer { free(target) }
                let basePath = String(cString: base), targetPath = String(cString: target)
                guard !content.hasPrefix("/"), targetPath == basePath || targetPath.hasPrefix(basePath + "/") else {
                    throw MigrationFailure("数据目录包含绝对路径或指向外部位置的符号链接，请使用应用专属迁移方式。")
                }
            }
        default:
            guard !hashContents else { throw MigrationFailure("目录包含套接字、设备或其他特殊文件，暂不支持通用迁移。") }
            kind = "special"; bytes = 0; content = ""
        }
        return .init(kind: kind, bytes: bytes, permissions: Int(status.st_mode & 0o7777), content: content,
                     attributes: hashContents ? try fileOperation(url, operation: "读取扩展属性") { try extendedAttributes(url, budget: budget) } : [:])
    }

    private static func digest(_ url: URL, budget: MigrationWorkBudget?, check: () throws -> Void, bytesRead: (Int) -> Void) throws -> String {
        let descriptor = try budget?.performIO { Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) } ?? Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else { throw MigrationFailure("文件属性在校验过程中发生变化。") }
        _ = fcntl(descriptor, F_NOCACHE, 1)
        var hash = SHA256(), offset: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        while true {
            try check(); try budget?.check()
            let count = try buffer.withUnsafeMutableBytes { bytes in
                try budget?.performIO { pread(descriptor, bytes.baseAddress, bytes.count, off_t(offset)) } ?? pread(descriptor, bytes.baseAddress, bytes.count, off_t(offset))
            }
            if count < 0 { if errno == EINTR { continue }; throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if count == 0 { break }
            try budget?.check(bytes: count)
            buffer.withUnsafeBytes { hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(count))) }
            offset += Int64(count); bytesRead(count)
        }
        return hex(hash.finalize())
    }

    private static func hex<C: Sequence>(_ bytes: C) -> String where C.Element == UInt8 {
        let alphabet = Array("0123456789abcdef".utf8)
        return String(decoding: bytes.flatMap { [alphabet[Int($0 >> 4)], alphabet[Int($0 & 15)]] }, as: UTF8.self)
    }

    private static func extendedAttributes(_ url: URL, budget: MigrationWorkBudget?) throws -> [String: String] {
        let count = try budget?.performIO { listxattr(url.path, nil, 0, XATTR_NOFOLLOW) } ?? listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
        guard count >= 0 else { throw attributeFailure(url, name: "listxattr", call: "listxattr", code: errno) }
        guard count <= 1024 * 1024 else { throw MigrationFailure("扩展属性超过迁移内存预算，已停止迁移。") }
        if count == 0 { return [:] }
        var buffer = [CChar](repeating: 0, count: count)
        guard try (budget?.performIO { listxattr(url.path, &buffer, buffer.count, XATTR_NOFOLLOW) } ?? listxattr(url.path, &buffer, buffer.count, XATTR_NOFOLLOW)) == count else { throw MigrationFailure("文件属性在校验过程中发生变化。") }
        let names = buffer.split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
        var values: [String: String] = [:]
        for name in names where isComparableExtendedAttribute(name) {
            let size = try budget?.performIO { getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW) } ?? getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard size >= 0 else { throw attributeFailure(url, name: name, call: "getxattr.size", code: errno) }
            guard size <= 16 * 1024 * 1024 else { throw MigrationFailure("扩展属性超过迁移内存预算，已停止迁移。") }
            var data = Data(count: size)
            let actual = try data.withUnsafeMutableBytes { bytes in try budget?.performIO { getxattr(url.path, name, bytes.baseAddress, size, 0, XATTR_NOFOLLOW) } ?? getxattr(url.path, name, bytes.baseAddress, size, 0, XATTR_NOFOLLOW) }
            guard actual == size else { throw attributeFailure(url, name: name, call: "getxattr.value", code: actual < 0 ? errno : EAGAIN) }
            values[name] = hex(SHA256.hash(data: data))
        }
        return values
    }

    /// Keep the OS-managed provenance value and copyfile defaults. Its opaque bytes are
    /// not a portable content invariant; do not remove, forge or rewrite them.
    static func isComparableExtendedAttribute(_ name: String) -> Bool {
        name != "com.apple.provenance"
    }
}
