import Darwin
import Foundation

enum SystemMetricsSampler {
    static func sample(volumes: StorageVolumesProviding = LocalVolumeInspector(),
                       diskSpace: DiskSpaceProviding = LocalVolumeInspector(),
                       diskIO: DiskIOProviding = LocalDiskIOReader()) throws -> BackgroundSystemSnapshot {
        var cpu = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let cpuResult = withUnsafeMutablePointer(to: &cpu) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard cpuResult == KERN_SUCCESS else { throw POSIXError(.EIO) }
        let ticks = withUnsafePointer(to: &cpu.cpu_ticks) { pointer in
            pointer.withMemoryRebound(to: UInt32.self, capacity: 4) { Array(UnsafeBufferPointer(start: $0, count: 4)) }
        }
        var memory = vm_statistics64_data_t()
        var memoryCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let memoryResult = withUnsafeMutablePointer(to: &memory) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(memoryCount)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &memoryCount) }
        }
        var pageSize: vm_size_t = 0
        guard memoryResult == KERN_SUCCESS, host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS else { throw POSIXError(.EIO) }
        let physical = ProcessInfo.processInfo.physicalMemory
        let used = (UInt64(memory.active_count) + UInt64(memory.wire_count) + UInt64(memory.compressor_page_count)) * UInt64(pageSize)
        // Retain the home-volume fields for existing scheduled-task consumers. A failed
        // capacity query must not suppress CPU, memory or other mounted-volume readings.
        let disk = try? diskSpace.space(at: FileManager.default.homeDirectoryForCurrentUser)
        let mounted = volumes.storageVolumes()
        var load = 0.0; _ = getloadavg(&load, 1)
        return .init(timestamp: Date(), workerPID: getpid(), cpuTicks: ticks, physicalMemory: physical,
                     activeMemory: min(physical, used), diskCapacity: disk?.capacity, diskAvailable: disk?.available,
                     loadAverage: load, storageVolumes: mounted, diskIOCounters: diskIO.counters(for: mounted))
    }
}
