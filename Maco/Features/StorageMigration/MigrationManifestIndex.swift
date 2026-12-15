import Darwin
import Foundation
import SQLite3

/// Immutable on-disk inventory. SQLite cache is bounded; cursors decode one row at a time.
final class MigrationManifestIndex {
    struct Info: Codable, Equatable {
        var version = 1
        let generation: UUID
        let recordID: UUID?
        let root: String
        let links: Bool
        let full: Bool
        var count = 0
        var bytes: Int64 = 0
        var files = 0
    }
    struct Reference: Codable, Equatable {
        let path: String
        let device: UInt64
        let inode: UInt64
        let info: Info
    }
    enum Order { case path, parentsFirst, childrenFirst }
    private let lock = NSRecursiveLock()
    private var db: OpaquePointer?
    private var insert: OpaquePointer?
    private var pending = 0
    private var sealed = false
    private let ownedTemporaryDirectory: URL?
    let url: URL
    private(set) var info: Info
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(directory: URL?, root: URL, links: Bool, full: Bool, recordID: UUID?) throws {
        let generation = UUID()
        let folder = directory ?? FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Maco-index-" + generation.uuidString, isDirectory: true)
        ownedTemporaryDirectory = directory == nil ? folder : nil
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard folder.resolvingSymlinksInPath().path == folder.path else { throw POSIXError(.EINVAL) }
        var status = stat()
        guard lstat(folder.path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR, status.st_uid == geteuid() else { throw POSIXError(.EINVAL) }
        url = folder.appendingPathComponent(generation.uuidString + ".sqlite")
        info = .init(generation: generation, recordID: recordID, root: root.path, links: links, full: full)
        let fd = open(url.path, O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC | O_RDWR, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        close(fd)
        try openDatabase(write: true)
        try execute("PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; CREATE TABLE entries(path TEXT PRIMARY KEY COLLATE BINARY, depth INTEGER NOT NULL, kind TEXT NOT NULL, payload BLOB NOT NULL) WITHOUT ROWID; CREATE INDEX traversal ON entries(kind,depth,path); CREATE INDEX kind_path ON entries(kind,path); CREATE INDEX hierarchy ON entries(depth,path); CREATE TABLE metadata(payload BLOB NOT NULL); BEGIN IMMEDIATE;")
        insert = try prepare("INSERT INTO entries VALUES(?,?,?,?)")
    }
    init(reference: Reference) throws {
        url = URL(fileURLWithPath: reference.path)
        info = reference.info; ownedTemporaryDirectory = nil
        guard info.version == 1, info.count > 0, info.files >= 0, info.files <= info.count, info.bytes >= 0,
              url.lastPathComponent == info.generation.uuidString + ".sqlite",
              url.resolvingSymlinksInPath().path == url.path else { throw POSIXError(.EINVAL) }
        let status = try Self.identity(url)
        guard UInt64(status.st_dev) == reference.device, UInt64(status.st_ino) == reference.inode else { throw POSIXError(.EINVAL) }
        try openDatabase(write: false)
        try execute("BEGIN;")
        let statement = try prepare("SELECT payload FROM metadata")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw failure() }
        let stored = try JSONDecoder().decode(Info.self, from: blob(statement, column: 0))
        guard stored == info, sqlite3_step(statement) == SQLITE_DONE else { throw POSIXError(.EINVAL) }
        sealed = true
    }
    deinit {
        sqlite3_finalize(insert)
        if let db { sqlite3_close_v2(db) }
        if let folder = ownedTemporaryDirectory { try? FileManager.default.removeItem(at: folder) }
    }
    private static func identity(_ url: URL) throws -> stat {
        var status = stat()
        guard lstat(url.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
              status.st_uid == geteuid(), status.st_nlink == 1 else { throw POSIXError(.EINVAL) }
        return status
    }
    private func openDatabase(write: Bool) throws {
        let flags = (write ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY) | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW
        // Foundation intentionally abbreviates /private/var as /var on macOS.
        // SQLite NOFOLLOW requires the physical system path, including that prefix.
        guard let physical = realpath(url.path, nil) else { throw POSIXError(.EINVAL) }
        defer { free(physical) }
        guard sqlite3_open_v2(physical, &db, flags, nil) == SQLITE_OK else { throw failure() }
        sqlite3_busy_timeout(db, 2000)
        try execute("PRAGMA cache_size=-8192; PRAGMA mmap_size=0; PRAGMA temp_store=FILE;")
        if !write { try execute("PRAGMA query_only=ON;") }
    }
    private func failure() -> MigrationFailure {
        MigrationFailure("磁盘清单读写失败，原始数据保留：" + (db.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite unavailable"))
    }
    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }
    fileprivate func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        return statement
    }
    private func blob(_ statement: OpaquePointer, column: Int32) throws -> Data {
        let size = Int(sqlite3_column_bytes(statement, column))
        guard size > 0, size <= 16 * 1024 * 1024, let pointer = sqlite3_column_blob(statement, column) else { throw POSIXError(.EINVAL) }
        return Data(bytes: pointer, count: size)
    }
    func append(_ path: String, _ entry: MigrationManifest.Entry, rowBudget: Int) throws {
        guard !sealed, let insert else { throw POSIXError(.EINVAL) }
        let data = try JSONEncoder().encode(entry)
        guard data.count + path.utf8.count + 256 < min(rowBudget, 16 * 1024 * 1024) else {
            throw MigrationFailure("单条文件清单超过内存预算，原始数据保留。")
        }
        sqlite3_reset(insert); sqlite3_clear_bindings(insert)
        guard sqlite3_bind_text(insert, 1, path, -1, transient) == SQLITE_OK,
              sqlite3_bind_int(insert, 2, Int32(path == "." ? 0 : path.split(separator: "/").count)) == SQLITE_OK,
              sqlite3_bind_text(insert, 3, entry.kind, -1, transient) == SQLITE_OK else { throw failure() }
        let bound = data.withUnsafeBytes { sqlite3_bind_blob(insert, 4, $0.baseAddress, Int32(data.count), transient) }
        guard bound == SQLITE_OK, sqlite3_step(insert) == SQLITE_DONE else { throw failure() }
        sqlite3_reset(insert); sqlite3_clear_bindings(insert)
        let (bytes, overflow) = info.bytes.addingReportingOverflow(entry.bytes)
        guard !overflow, bytes >= 0 else { throw POSIXError(.EOVERFLOW) }
        info.count += 1; info.bytes = bytes
        if entry.kind != "directory" { info.files += 1 }
        pending += 1
        if pending == 2048 { try execute("COMMIT; BEGIN IMMEDIATE;"); pending = 0 }
    }
    func finish() throws {
        guard !sealed else { return }
        sqlite3_finalize(insert); insert = nil
        let statement = try prepare("INSERT INTO metadata VALUES(?)")
        defer { sqlite3_finalize(statement) }
        let data = try JSONEncoder().encode(info)
        let bound = data.withUnsafeBytes { sqlite3_bind_blob(statement, 1, $0.baseAddress, Int32(data.count), transient) }
        guard bound == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
        try execute("COMMIT; PRAGMA query_only=ON;")
        guard chmod(url.path, 0o400) == 0 else { throw POSIXError(.EIO) }
        try MigrationDurability.synchronize(url)
        sealed = true
    }
    func reference() throws -> Reference {
        guard sealed else { throw POSIXError(.EINVAL) }
        let status = try Self.identity(url)
        return .init(path: url.path, device: UInt64(status.st_dev), inode: UInt64(status.st_ino), info: info)
    }
    func entry(_ path: String) throws -> MigrationManifest.Entry? {
        lock.lock(); defer { lock.unlock() }
        let statement = try prepare("SELECT payload FROM entries WHERE path=?")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_text(statement, 1, path, -1, transient) == SQLITE_OK else { throw failure() }
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw failure() }
        return try JSONDecoder().decode(MigrationManifest.Entry.self, from: blob(statement, column: 0))
    }
    func cursor(kind: String? = nil, order: Order = .path) throws -> Cursor {
        lock.lock(); defer { lock.unlock() }
        guard sealed else { throw POSIXError(.EINVAL) }
        let sort: String
        switch order { case .path: sort = "path"; case .parentsFirst: sort = "depth,path"; case .childrenFirst: sort = "depth DESC,path DESC" }
        let filter = kind == nil ? "" : " WHERE kind=?"
        let statement = try prepare("SELECT path,payload FROM entries" + filter + " ORDER BY " + sort)
        if let kind, sqlite3_bind_text(statement, 1, kind, -1, transient) != SQLITE_OK { sqlite3_finalize(statement); throw failure() }
        return Cursor(index: self, statement: statement)
    }
    final class Cursor {
        private let index: MigrationManifestIndex
        private let statement: OpaquePointer
        private var ended = false
        fileprivate init(index: MigrationManifestIndex, statement: OpaquePointer) { self.index = index; self.statement = statement }
        deinit { index.lock.lock(); sqlite3_finalize(statement); index.lock.unlock() }
        func next() throws -> (String, MigrationManifest.Entry)? {
            index.lock.lock(); defer { index.lock.unlock() }
            guard !ended else { return nil }
            return try autoreleasepool {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { ended = true; return nil }
                guard result == SQLITE_ROW, let name = sqlite3_column_text(statement, 0) else { throw index.failure() }
                return (String(cString: name), try JSONDecoder().decode(MigrationManifest.Entry.self, from: index.blob(statement, column: 1)))
            }
        }
    }
}
