import Foundation

/// Persisted with each transaction so checkpoints and the signed worker use the reviewed limits.
struct MigrationExecutionPolicy: Codable, Equatable {
    let sourceVolumeID: String
    let targetVolumeID: String
    let measuredAt: Date
    var archiveThreads: Int
    var copyWorkers: Int
    var cpuCores: Double
    var memoryBytes: UInt64
    var ioBytesPerSecond: Double

    var limits: MigrationResourceLimits {
        var value = MigrationResourceLimits.balanced
        let cores = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        value.cpuFraction = cpuCores.isFinite ? max(1, min(Double(cores) + 0.5, cpuCores)) : 1
        let minimumMemory: UInt64 = 1024 * 1024 * 1024
        let maximumMemory: UInt64 = min(UInt64(4 * 1024 * 1024 * 1024), ProcessInfo.processInfo.physicalMemory / 4)
        value.memoryBytes = max(minimumMemory, min(memoryBytes, maximumMemory))
        let mib = Double(1024 * 1024)
        if ioBytesPerSecond.isFinite { value.bytesPerSecond = max(16 * mib, min(1024 * mib, ioBytesPerSecond)) }
        else { value.bytesPerSecond = 256 * mib }
        value.copyWorkers = max(1, min(cores, min(4, copyWorkers)))
        value.archiveThreads = max(1, min(cores, min(4, archiveThreads)))
        return value
    }
    var summary: String {
        let value = limits
        return L10n.format("压缩 %d 线程 · 复制 %d 并发 · CPU 约 %@ 核 · 内存上限 %@ · I/O %@/s",
            value.archiveThreads, value.copyWorkers, String(format: "%.1f", value.cpuFraction),
            ByteCountFormatter.string(fromByteCount: Int64(value.memoryBytes), countStyle: .memory),
            ByteCountFormatter.string(fromByteCount: Int64(value.bytesPerSecond), countStyle: .memory))
    }
}

struct MigrationPerformanceRecommendation {
    let policy: MigrationExecutionPolicy
    let archiveVolume: MigrationArchiveVolume
    let reasons: [String]
}

enum MigrationPerformancePlanner {
    static func recommend(_ report: SystemPerformanceReport, bytes: Int64, files: Int,
                          availableMemory: UInt64? = nil) -> MigrationPerformanceRecommendation {
        let mib = 1024.0 * 1024
        let available = min(report.availableMemory, availableMemory ?? report.availableMemory)
        let maximumMemory: UInt64 = 4 * 1024 * 1024 * 1024
        let memory = min(maximumMemory, min(report.physicalMemory / 8, available / 2))
        let memoryCap = max(UInt64(1024 * 1024 * 1024), memory)
        let maxWorkers = max(1, min(4, min(report.processorCount / 2, report.testedWorkers)))
        let scales = report.parallelHashBytesPerSecond >= report.singleCoreHashBytesPerSecond * 1.25
        let slow = min(report.source.readBytesPerSecond, report.target.writeBytesPerSecond) < 140 * mib ||
            min(report.source.synchronizedFilesPerSecond, report.target.synchronizedFilesPerSecond) < 100
        let fast = min(report.source.readBytesPerSecond, report.target.writeBytesPerSecond) >= 450 * mib
        let enoughMemory = available >= 2 * 1024 * 1024 * 1024 && report.memoryCopyBytesPerSecond >= 1024 * mib
        let parallel = !slow && scales && enoughMemory
        let copyWorkers = parallel ? min(maxWorkers, fast ? 4 : 2) : 1
        // 7z's CPU workers can still help on a slow target when compression is the bottleneck.
        let compressionBottleneck = report.singleCoreHashBytesPerSecond < report.source.readBytesPerSecond * 2
        let archiveThreads = scales && enoughMemory && (!slow || compressionBottleneck) ? min(maxWorkers, 4) : 1
        let bottleneck = min(report.source.readBytesPerSecond, min(report.target.readBytesPerSecond, report.target.writeBytesPerSecond))
        let io = max(16 * mib, min(1024 * mib, bottleneck * 0.85))
        let manySmallFiles = files > 10_000 && bytes / Int64(max(1, files)) < 1024 * 1024
        let volume: MigrationArchiveVolume = slow || available < 2 * 1024 * 1024 * 1024 ? .mib256 : (fast && bytes >= 8 * 1024 * 1024 * 1024 ? .gib1 : .mib512)
        var reasons = [L10n.tr(slow ? "磁盘吞吐或小文件同步较慢，降低复制并发以减少争抢。" : "根据磁盘读写及 CPU 并行测试选择有限并发。")]
        if manySmallFiles { reasons.append(L10n.tr("海量小文件优先推荐 7z 分包，减少直接复制的元数据开销。")) }
        reasons.append(L10n.tr("批量项目顺序提交；项目内并发共享总资源预算，内存或温度压力出现时自动让步。"))
        return .init(policy: .init(sourceVolumeID: report.source.volumeID, targetVolumeID: report.target.volumeID, measuredAt: report.measuredAt,
            archiveThreads: archiveThreads, copyWorkers: copyWorkers, cpuCores: Double(max(archiveThreads, copyWorkers)) + 0.5,
            memoryBytes: memoryCap, ioBytesPerSecond: io), archiveVolume: volume, reasons: reasons)
    }
}

extension MigrationRequest {
    func withPerformancePolicy(_ policy: MigrationExecutionPolicy?, volume: MigrationArchiveVolume? = nil) -> Self {
        .init(application: application, sourceParent: sourceParent, directoryName: directoryName, targetRoot: targetRoot,
              profile: profile, transferMethod: transferMethod, archiveVolume: volume ?? archiveVolume, performancePolicy: policy)
    }
}

extension MigrationPlan {
    func withPerformancePolicy(_ policy: MigrationExecutionPolicy?, volume: MigrationArchiveVolume? = nil) -> Self {
        .init(request: request.withPerformancePolicy(policy, volume: volume), sourceVolumeID: sourceVolumeID, targetVolumeID: targetVolumeID,
              fileCount: fileCount, bytes: bytes, requiredBytes: requiredBytes, ignoredMetadataCount: ignoredMetadataCount, allocatedBytes: allocatedBytes)
    }
}
