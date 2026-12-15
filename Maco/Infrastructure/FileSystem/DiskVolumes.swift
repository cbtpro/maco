import Darwin
import Foundation

/// Facts about any readable volume. Eligibility (e.g. migration requires APFS) belongs to the caller.
struct DiskVolume: Equatable {
    let id: String
    let isInternal: Bool
    let isLocal: Bool
    let isReadOnly: Bool
    let supportsLinks: Bool
    let available: Int64
    var fileSystem = "unknown"
    var capacity: Int64? = nil
    var isAppleFormat: Bool { DiskFileSystem.isAppleNative(fileSystem) }
}

struct MountedDisk {
    let url: URL
    let name: String
    let volume: DiskVolume
}

struct DiskSpace: Codable, Equatable {
    let capacity: Int64?
    let available: Int64?
}

/// Read-only storage information, independent of migration eligibility and directory access.
struct StorageVolume: Identifiable, Codable, Equatable {
    let id: String
    let url: URL
    let name: String
    let isInternal: Bool?
    let isReadOnly: Bool?
    let format: String?
    let space: DiskSpace

    var used: Int64? {
        guard let capacity = space.capacity, capacity >= 0,
              let available = space.available, available >= 0 else { return nil }
        return capacity - min(capacity, available)
    }

    var usedFraction: Double? {
        guard let capacity = space.capacity, capacity > 0, let used else { return nil }
        return Double(used) / Double(capacity)
    }
}

protocol StorageVolumesProviding {
    func storageVolumes() -> [StorageVolume]
}

protocol DiskSpaceProviding {
    func space(at url: URL) throws -> DiskSpace
}

protocol VolumeInspecting {
    func volume(at url: URL) throws -> DiskVolume
}

struct LocalVolumeInspector: VolumeInspecting, DiskSpaceProviding, StorageVolumesProviding {
    func storageVolumes() -> [StorageVolume] {
        let keys: Set<URLResourceKey> = [.volumeUUIDStringKey, .volumeLocalizedNameKey, .volumeIsInternalKey,
            .volumeIsReadOnlyKey, .volumeLocalizedFormatDescriptionKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsLocalKey],
                                                       options: [.skipHiddenVolumes]) ?? []
        var seen = Set<String>()
        return urls.compactMap { url -> StorageVolume? in
            // Check locality before requesting capacity so an unavailable network share cannot stall the overview.
            guard (try? url.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == true else { return nil }
            let values = try? url.resourceValues(forKeys: keys)
            let path = url.standardizedFileURL
            let id = values?.volumeUUIDString ?? path.path
            guard seen.insert(id).inserted else { return nil }
            return StorageVolume(id: id, url: path,
                name: values?.volumeLocalizedName ?? (path.path == "/" ? "/" : path.lastPathComponent),
                isInternal: values?.volumeIsInternal, isReadOnly: values?.volumeIsReadOnly,
                format: values?.volumeLocalizedFormatDescription,
                space: .init(capacity: values?.volumeTotalCapacity.map(Int64.init),
                             available: values?.volumeAvailableCapacity.map(Int64.init)))
        }.sorted {
            if ($0.isInternal == true) != ($1.isInternal == true) { return $0.isInternal == true }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    // Space-only consumers do not require volume identity, link support, or migration eligibility.
    func space(at url: URL) throws -> DiskSpace {
        guard url.isFileURL else { throw POSIXError(.EINVAL) }
        let values = try url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        return .init(capacity: values.volumeTotalCapacity.map(Int64.init), available: values.volumeAvailableCapacity.map(Int64.init))
    }

    func volume(at url: URL) throws -> DiskVolume {
        guard url.isFileURL else { throw POSIXError(.EINVAL) }
        let values = try url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeIsInternalKey, .volumeIsLocalKey,
            .volumeIsReadOnlyKey, .volumeSupportsSymbolicLinksKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey])
        guard let id = values.volumeUUIDString, let internalDisk = values.volumeIsInternal,
              let local = values.volumeIsLocal, let readOnly = values.volumeIsReadOnly,
              let links = values.volumeSupportsSymbolicLinks, let available = values.volumeAvailableCapacity else {
            throw VolumeInspectionError.incompleteProperties
        }
        return .init(id: id, isInternal: internalDisk, isLocal: local, isReadOnly: readOnly,
                     supportsLinks: links, available: Int64(available), fileSystem: try DiskFileSystem.name(at: url), capacity: values.volumeTotalCapacity.map(Int64.init))
    }

    func mountedDisks(localOnly: Bool = false) -> [MountedDisk] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeLocalizedNameKey, .volumeIsLocalKey], options: [.skipHiddenVolumes]) ?? []).compactMap { url in
            // Filter remote mounts before statfs so local-only consumers do not inspect a network filesystem.
            if localOnly, (try? url.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal != true { return nil }
            guard let volume = try? volume(at: url) else { return nil }
            let name = (try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName ?? url.lastPathComponent
            return .init(url: url.standardizedFileURL, name: name, volume: volume)
        }
    }
}

enum VolumeInspectionError: Error { case incompleteProperties }

enum DiskFileSystem {
    static func isAppleNative(_ name: String) -> Bool { ["apfs", "hfs"].contains(name.lowercased()) }
    static func title(_ name: String) -> String {
        switch name.lowercased() {
        case "apfs": return "APFS"
        case "hfs": return "HFS+"
        default: return name.uppercased()
        }
    }
    static func name(at url: URL) throws -> String {
        guard url.isFileURL else { throw POSIXError(.EINVAL) }
        var value = statfs()
        guard statfs(url.path, &value) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return withUnsafePointer(to: &value.f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0).lowercased() }
        }
    }
}
