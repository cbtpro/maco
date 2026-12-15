import CryptoKit
import Darwin
import Foundation

struct DiskPerformanceSample: Codable, Equatable {
    let volumeID: String
    let readBytesPerSecond: Double
    let writeBytesPerSecond: Double
    let synchronizedFilesPerSecond: Double
}

struct SystemPerformanceReport: Codable, Equatable {
    let measuredAt: Date
    let hardware: String
    let processorCount: Int
    let physicalMemory: UInt64
    let availableMemory: UInt64
    let singleCoreHashBytesPerSecond: Double
    let parallelHashBytesPerSecond: Double
    let testedWorkers: Int
    let memoryCopyBytesPerSecond: Double
    let source: DiskPerformanceSample
    let target: DiskPerformanceSample

    static var hardwareIdentity: String {
        let info = ProcessInfo.processInfo
        func hardwareString(_ name: String) -> String {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0, size <= 1024 else { return "unknown" }
            var bytes = [CChar](repeating: 0, count: size)
            guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "unknown" }
            return String(cString: bytes)
        }
        return "\(hardwareString("hw.model")):\(hardwareString("machdep.cpu.brand_string")):\(info.processorCount):\(info.physicalMemory):\(info.operatingSystemVersionString)"
    }
    func reusable(sourceID: String, targetID: String, now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(measuredAt)
        let rates = [singleCoreHashBytesPerSecond, parallelHashBytesPerSecond, memoryCopyBytesPerSecond,
                     source.readBytesPerSecond, source.writeBytesPerSecond, source.synchronizedFilesPerSecond,
                     target.readBytesPerSecond, target.writeBytesPerSecond, target.synchronizedFilesPerSecond]
        return age >= 0 && age < 30 * 60 && hardware == Self.hardwareIdentity && source.volumeID == sourceID && target.volumeID == targetID &&
            processorCount > 0 && (1...4).contains(testedWorkers) && physicalMemory > 0 && rates.allSatisfy { $0.isFinite && $0 > 0 }
    }
}

/// Bounded synthetic tests, usable by other features. Never reads or rewrites application data.
/// Disk rates are short uncached samples, not a sustained-throughput guarantee.
enum SystemPerformanceProbe {
    private static let probeLock = NSLock()
    struct Configuration {
        var diskBytes = 64 * 1024 * 1024
        var sampleSeconds = 0.2
        var metadataFiles = 16
    }
    static func availableMemory() throws -> UInt64 {
        var memory = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &memory) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        var page: vm_size_t = 0
        guard result == KERN_SUCCESS, host_page_size(mach_host_self(), &page) == KERN_SUCCESS else { throw POSIXError(.EIO) }
        return min(ProcessInfo.processInfo.physicalMemory, (UInt64(memory.free_count) + UInt64(memory.inactive_count)) * UInt64(page))
    }
    static func checkPressure() throws {
        var level: Int32 = 0, size = MemoryLayout<Int32>.size
        let heat = ProcessInfo.processInfo.thermalState
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0,
              level < 2, heat != .serious, heat != .critical else { throw ProbeError.busy }
    }
    static func run(sourceDirectory: URL, targetDirectory: URL, sourceID: String, targetID: String,
                    configuration: Configuration = .init(), check: @escaping () throws -> Void = {},
                    pressureCheck: () throws -> Void = checkPressure,
                    progress: (String) -> Void = { _ in }) throws -> SystemPerformanceReport {
        guard probeLock.try() else { throw ProbeError.busy }
        defer { probeLock.unlock() }
        guard (1024 * 1024...64 * 1024 * 1024).contains(configuration.diskBytes),
              (0.01...0.5).contains(configuration.sampleSeconds), (1...32).contains(configuration.metadataFiles) else { throw POSIXError(.EINVAL) }
        func checked() throws { try check(); try pressureCheck() }
        try checked()
        let memory = try availableMemory()
        guard memory >= 512 * 1024 * 1024 else { throw ProbeError.busy }
        let workers = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        progress("正在测试 CPU 性能")
        let single = try hashRate(workers: 1, seconds: configuration.sampleSeconds, check: checked)
        let parallel = workers > 1 ? try hashRate(workers: workers, seconds: configuration.sampleSeconds, check: checked) : single
        progress("正在测试内存性能")
        let memoryRate = try memoryRate(seconds: configuration.sampleSeconds, check: checked)
        progress("正在测试来源磁盘性能")
        let source = try disk(sourceDirectory, id: sourceID, configuration: configuration, check: checked)
        progress("正在测试目标磁盘性能")
        let target = try disk(targetDirectory, id: targetID, configuration: configuration, check: checked)
        return .init(measuredAt: Date(), hardware: SystemPerformanceReport.hardwareIdentity,
            processorCount: ProcessInfo.processInfo.activeProcessorCount, physicalMemory: ProcessInfo.processInfo.physicalMemory,
            availableMemory: memory, singleCoreHashBytesPerSecond: single, parallelHashBytesPerSecond: parallel,
            testedWorkers: workers, memoryCopyBytesPerSecond: memoryRate, source: source, target: target)
    }
    private static func hashRate(workers: Int, seconds: Double, check: () throws -> Void) throws -> Double {
        let lock = NSLock()
        var total = 0.0, failure: Error?
        let start = ProcessInfo.processInfo.systemUptime
        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            do {
                let data = Data(repeating: 0x6d, count: 1024 * 1024)
                var bytes = 0.0, checksum: UInt8 = 0
                let end = ProcessInfo.processInfo.systemUptime + seconds
                repeat {
                    try check()
                    checksum ^= SHA256.hash(data: data).withUnsafeBytes { $0[0] }
                    bytes += Double(data.count)
                } while ProcessInfo.processInfo.systemUptime < end
                // Retain the actual digest result, including in optimized builds.
                lock.lock(); total += bytes + Double(checksum) * 0.000001; lock.unlock()
            } catch { lock.lock(); if failure == nil { failure = error }; lock.unlock() }
        }
        if let failure { throw failure }
        return total / max(0.000001, ProcessInfo.processInfo.systemUptime - start)
    }
    private static func memoryRate(seconds: Double, check: () throws -> Void) throws -> Double {
        let count = 16 * 1024 * 1024
        let input = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 4096)
        let output = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 4096)
        defer { input.deallocate(); output.deallocate() }
        memset(input, 0x5a, count)
        let start = ProcessInfo.processInfo.systemUptime
        var bytes = 0.0
        repeat {
            try check(); memcpy(output, input, count); bytes += Double(count)
        } while ProcessInfo.processInfo.systemUptime - start < seconds
        guard output.load(as: UInt8.self) == 0x5a else { throw POSIXError(.EIO) }
        return bytes / max(0.000001, ProcessInfo.processInfo.systemUptime - start)
    }

    private static func disk(_ parent: URL, id: String, configuration: Configuration, check: () throws -> Void) throws -> DiskPerformanceSample {
        var fs = statfs()
        guard statfs(parent.path, &fs) == 0, Double(fs.f_bavail) * Double(fs.f_bsize) >= 256 * 1024 * 1024 else { throw ProbeError.space }
        let directory = parent.appendingPathComponent(".maco-performance-" + UUID().uuidString, isDirectory: true)
        guard mkdir(directory.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { _ = rmdir(directory.path) } // Never recursively deletes an unknown item.
        let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw POSIXError(.EIO) }
        defer { close(dir) }
        let fd = openat(dir, "sample", O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd); _ = unlinkat(dir, "sample", 0) }
        guard fcntl(fd, F_NOCACHE, 1) == 0 else { throw POSIXError(.EIO) }
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        buffer.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        func boundedCheck() throws {
            try check()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw ProbeError.timeout }
        }
        let writeStart = ProcessInfo.processInfo.systemUptime
        var written = 0
        while written < configuration.diskBytes {
            try boundedCheck()
            let amount = min(buffer.count, configuration.diskBytes - written)
            let size = buffer.withUnsafeBytes { pwrite(fd, $0.baseAddress, amount, off_t(written)) }
            if size < 0, errno == EINTR { continue }
            guard size > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            written += size
        }
        guard fsync(fd) == 0 else { throw POSIXError(.EIO) }
        let writeRate = Double(written) / max(0.000001, ProcessInfo.processInfo.systemUptime - writeStart)
        let readStart = ProcessInfo.processInfo.systemUptime
        var readBytes = 0
        while readBytes < written {
            try boundedCheck()
            let size = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, min($0.count, written - readBytes), off_t(readBytes)) }
            if size < 0, errno == EINTR { continue }
            guard size > 0 else { throw POSIXError(.EIO) }
            readBytes += size
        }
        let readRate = Double(readBytes) / max(0.000001, ProcessInfo.processInfo.systemUptime - readStart)
        let metadataStart = ProcessInfo.processInfo.systemUptime
        for index in 0..<configuration.metadataFiles {
            try boundedCheck()
            let name = "metadata-\(index)"
            let file = openat(dir, name, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard file >= 0 else { throw POSIXError(.EIO) }
            defer { close(file); _ = unlinkat(dir, name, 0) }
            guard fsync(file) == 0 else { throw POSIXError(.EIO) }
        }
        let metadataRate = Double(configuration.metadataFiles) / max(0.000001, ProcessInfo.processInfo.systemUptime - metadataStart)
        return .init(volumeID: id, readBytesPerSecond: readRate, writeBytesPerSecond: writeRate, synchronizedFilesPerSecond: metadataRate)
    }
    enum ProbeError: LocalizedError {
        case busy, space, timeout
        var errorDescription: String? {
            switch self {
            case .busy: return L10n.tr("系统繁忙，暂不运行性能测试；保留默认安全策略。")
            case .space: return L10n.tr("性能测试需要每块磁盘至少 256 MiB 可用空间。")
            case .timeout: return L10n.tr("磁盘性能测试超时，已清理测试文件；可使用默认策略。")
            }
        }
    }
}

/// Small local cache, keyed by both volume identities and the current hardware/OS signature.
struct SystemPerformanceCache {
    let defaults: UserDefaults
    private let key = "system_performance_reports_v1"
    func load(source: String, target: String) -> SystemPerformanceReport? {
        reports.first { $0.reusable(sourceID: source, targetID: target) }
    }
    private var reports: [SystemPerformanceReport] {
        guard let data = defaults.data(forKey: key), data.count <= 256 * 1024 else { return [] }
        return (try? JSONDecoder().decode([SystemPerformanceReport].self, from: data)) ?? []
    }
    func save(_ report: SystemPerformanceReport) {
        let values = [report] + reports.filter { $0.source.volumeID != report.source.volumeID || $0.target.volumeID != report.target.volumeID }.prefix(7)
        if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: key) }
    }
}
