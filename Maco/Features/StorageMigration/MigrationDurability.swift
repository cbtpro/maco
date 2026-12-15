import Darwin
import Foundation

/// Flush copied files before removing the internal original; atomic journal replacement alone is insufficient.
enum MigrationDurability {
    /// Fixed transaction roots only; the helper never accepts an arbitrary fsync path.
    static func backgroundTree(_ operation: MigrationBackgroundJob.Operation, record: MigrationRecord,
                               budget: MigrationWorkBudget, progress: (Int64, Int) -> Void,
                               check: () throws -> Void) throws {
        let root: URL
        switch operation {
        case .syncBackup: root = record.backup
        case .syncData: root = record.destination
        case .syncRestore: root = record.restoreStaging
        default: throw MigrationFailure("后台任务参数无效。")
        }
        guard root.resolvingSymlinksInPath().path == root.path else { throw MigrationFailure("后台任务参数无效。") }
        let manifest = try MigrationManifest.inventory(root, record: record, budget: budget, check: check)
        // fileCount traverses the manifest. Compute it once, not once per synced entry.
        let totalFiles = manifest.fileCount
        var files = 0
        try tree(root, manifest: manifest) {
            try check(); try budget.check(entry: true)
            files += 1; progress(0, min(files, totalFiles))
        }
    }

    static func synchronize(_ url: URL, directory: Bool = false) throws {
        try FileSystemDurability.synchronize(url, directory: directory)
    }
    static func tree(_ root: URL, manifest: MigrationManifest, check: () throws -> Void) throws {
        try manifest.forEach(kind: "file") { relative, _ in
            try check()
            try synchronize(root.appendingPathComponent(relative))
        }
        // Commit directory entries after file contents, from leaves to root.
        try manifest.forEach(kind: "directory", order: .childrenFirst) { relative, _ in
            try check()
            try synchronize(relative == "." ? root : root.appendingPathComponent(relative), directory: true)
        }
    }
}
