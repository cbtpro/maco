import Foundation

struct SystemOverview: Equatable {
    let operatingSystem: String
    let physicalMemory: UInt64
    let volumes: [StorageVolume]
}

protocol SystemOverviewProviding {
    func fetch() -> SystemOverview
}

struct LocalSystemOverviewProvider: SystemOverviewProviding {
    private let volumes: StorageVolumesProviding
    init(volumes: StorageVolumesProviding = LocalVolumeInspector()) { self.volumes = volumes }
    func fetch() -> SystemOverview {
        let process = ProcessInfo.processInfo
        return SystemOverview(
            operatingSystem: process.operatingSystemVersionString,
            physicalMemory: process.physicalMemory,
            volumes: volumes.storageVolumes()
        )
    }
}
