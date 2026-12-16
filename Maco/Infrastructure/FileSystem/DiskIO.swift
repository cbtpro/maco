import Darwin
import Foundation
import IOKit
import IOKit.storage

struct DiskIOCounter: Codable, Equatable {
    let deviceID: UInt64
    let deviceName: String
    let uptime: TimeInterval
    let bytesRead: UInt64
    let bytesWritten: UInt64
}

struct DiskIORate: Equatable {
    let readBytesPerSecond: Double
    let writeBytesPerSecond: Double

    init?(current: DiskIOCounter, previous: DiskIOCounter) {
        let elapsed = current.uptime - previous.uptime
        guard current.deviceID == previous.deviceID, current.deviceName == previous.deviceName,
              elapsed.isFinite, elapsed > 0,
              current.bytesRead >= previous.bytesRead, current.bytesWritten >= previous.bytesWritten else { return nil }
        let read = Double(current.bytesRead - previous.bytesRead) / elapsed
        let write = Double(current.bytesWritten - previous.bytesWritten) / elapsed
        guard read.isFinite, write.isFinite else { return nil }
        readBytesPerSecond = read; writeBytesPerSecond = write
    }
}

enum DiskIOActivity: Equatable {
    case waiting, unavailable
    case active(DiskIORate)
}

protocol DiskIOProviding {
    func counters(for volumes: [StorageVolume]) -> [String: DiskIOCounter]
}

/// Reads public kernel counters, without launching tools or opening volume contents.
struct LocalDiskIOReader: DiskIOProviding {
    #if MACO_APP_STORE
    // Public Web snapshots expose intervals since this process started, never system boot time.
    private static let samplingOrigin = ProcessInfo.processInfo.systemUptime
    #endif
    func counters(for volumes: [StorageVolume]) -> [String: DiskIOCounter] {
        var result: [String: DiskIOCounter] = [:]
        for volume in volumes {
            if let value = counter(at: volume.url) { result[volume.id] = value }
        }
        return result
    }

    private var sampleTime: TimeInterval {
        #if MACO_APP_STORE
        let origin = Self.samplingOrigin
        return max(0, ProcessInfo.processInfo.systemUptime - origin)
        #else
        return ProcessInfo.processInfo.systemUptime
        #endif
    }

    private func counter(at url: URL) -> DiskIOCounter? {
        var filesystem = statfs()
        guard url.isFileURL, statfs(url.path, &filesystem) == 0 else { return nil }
        let mount = withUnsafePointer(to: &filesystem.f_mntonname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        // An ejected disk can leave its former directory on the containing disk. Do
        // not accidentally attribute that containing disk's traffic to the old volume.
        guard URL(fileURLWithPath: mount).standardizedFileURL == url.standardizedFileURL else { return nil }
        let source = withUnsafePointer(to: &filesystem.f_mntfromname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        guard source.hasPrefix("/dev/"),
              let match = IOBSDNameMatching(kIOMainPortDefault, 0, String(source.dropFirst(5))) else { return nil }
        var entry = IOServiceGetMatchingService(kIOMainPortDefault, match)
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        var deviceName = ""
        // APFS snapshots/volumes are synthesized devices. Walk to their backing storage
        // driver; never mistake the APFS container's own Statistics for physical I/O.
        for _ in 0..<64 {
            if IOObjectConformsTo(entry, kIOBlockStorageDriverClass) != 0 {
                guard let statistics = IORegistryEntryCreateCFProperty(entry, kIOBlockStorageDriverStatisticsKey as CFString,
                    kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
                    let read = statistics[kIOBlockStorageDriverStatisticsBytesReadKey] as? NSNumber,
                    let write = statistics[kIOBlockStorageDriverStatisticsBytesWrittenKey] as? NSNumber else { return nil }
                var identifier: UInt64 = 0
                guard IORegistryEntryGetRegistryEntryID(entry, &identifier) == KERN_SUCCESS else { return nil }
                return .init(deviceID: identifier, deviceName: deviceName, uptime: sampleTime,
                             bytesRead: read.uint64Value, bytesWritten: write.uint64Value)
            }
            if let name = IORegistryEntryCreateCFProperty(entry, kIOBSDNameKey as CFString,
                kCFAllocatorDefault, 0)?.takeRetainedValue() as? String { deviceName = name }
            guard let parent = uniqueParent(of: entry) else { return nil }
            IOObjectRelease(entry); entry = parent
        }
        return nil
    }

    private func uniqueParent(of entry: io_registry_entry_t) -> io_registry_entry_t? {
        var parents: io_iterator_t = 0
        guard IORegistryEntryGetParentIterator(entry, kIOServicePlane, &parents) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(parents) }
        let parent = IOIteratorNext(parents)
        guard parent != 0 else { return nil }
        let other = IOIteratorNext(parents)
        // Multi-device storage cannot be attributed to one physical disk by this path.
        guard other == 0 else { IOObjectRelease(parent); IOObjectRelease(other); return nil }
        return parent
    }
}
