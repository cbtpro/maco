import Foundation

struct SystemOverview: Equatable {
    let operatingSystem: String
    let physicalMemory: UInt64
    let diskCapacity: Int64?
    let diskAvailable: Int64?
}

protocol SystemOverviewProviding {
    func fetch() -> SystemOverview
}

struct LocalSystemOverviewProvider: SystemOverviewProviding {
    func fetch() -> SystemOverview {
        let process = ProcessInfo.processInfo
        // Read the volume containing the user's home directory, not an assumed disk.
        let volume = try? FileManager.default.homeDirectoryForCurrentUser.resourceValues(
            forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]
        )
        return SystemOverview(
            operatingSystem: process.operatingSystemVersionString,
            physicalMemory: process.physicalMemory,
            diskCapacity: volume?.volumeTotalCapacity.map(Int64.init),
            diskAvailable: volume?.volumeAvailableCapacity.map(Int64.init)
        )
    }
}
