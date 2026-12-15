import Foundation

/// Isolates original-path changes from copying and verification for future app adapters.
protocol MigrationPathRedirecting {
    func install(_ record: MigrationRecord) throws
    func verify(_ record: MigrationRecord) throws
    func remove(_ record: MigrationRecord) throws
}

struct SymbolicLinkMigrationRedirector: MigrationPathRedirecting {
    func install(_ record: MigrationRecord) throws {
        do { try DirectoryLinks.create(at: record.source, destination: record.destination) }
        catch let error as POSIXError where error.code == .EEXIST {
            throw MigrationFailure("原路径已被其他数据占用，不会覆盖或删除。")
        }
    }
    func verify(_ record: MigrationRecord) throws {
        guard DirectoryLinks.matches(record.source, destination: record.destination) else {
            throw MigrationFailure("原路径已被其他数据占用，不会覆盖或删除。")
        }
    }
    func remove(_ record: MigrationRecord) throws {
        try verify(record)
        try DirectoryLinks.remove(at: record.source, expectedDestination: record.destination)
    }
}
