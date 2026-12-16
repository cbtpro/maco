import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor
enum MigrationRuntime {
    static let engine: MigrationEngine = {
        let journal: MigrationJournal
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
            journal = MigrationJournal(directory: FileManager.default.temporaryDirectory.appendingPathComponent("MacoMigrationPreview-" + UUID().uuidString))
        } else { journal = MigrationJournal() }
        return MigrationEngine(journal: journal, applications: MigrationApplicationController())
    }()
}

@MainActor
final class StorageMigrationViewModel: ObservableObject {
    static let shared = StorageMigrationViewModel()
    @Published private(set) var application: MigrationApplication?
    @Published private(set) var sourceParent: MigrationLocation?
    @Published private(set) var targetRoot: MigrationLocation?
    @Published private(set) var directories: [String] = []
    @Published var transferMethod: MigrationTransferMethod = .sevenZip { didSet { if oldValue != transferMethod { reviewRevision = nil } } }
    @Published var archiveVolume: MigrationArchiveVolume = .mib512 { didSet { if oldValue != archiveVolume { reviewRevision = nil } } }
    @Published var directoryName = "" { didSet { plan = nil } }
    @Published private(set) var plan: MigrationPlan? { didSet { if plan == nil { batchPlans = []; reviewRevision = nil; performanceReport = nil; performanceNotice = nil } } }
    @Published private(set) var reviewRevision: UUID?
    @Published private(set) var batchPlans: [MigrationPlan] = []
    @Published private(set) var batchQueue: [MigrationBatchItem] = [] { didSet { saveBatchQueue() } }
    @Published private(set) var batchPhase: MigrationBatchPhase = .finished { didSet { saveBatchQueue() } }
    private func saveBatchQueue() {
        guard let selectionDefaults else { return }
        if let data = try? JSONEncoder().encode(MigrationBatchSnapshot(phase: batchPhase, items: batchQueue)) {
            selectionDefaults.set(data, forKey: "migration_batch_queue_v1")
        }
    }

    @Published private(set) var performanceReport: SystemPerformanceReport?
    @Published private(set) var performanceNotice: String?

    /// Runs once per volume pair (30-minute cache); transfer-only changes never rescan or benchmark.
    private func tunePerformance(_ values: [MigrationPlan], cancellation: MigrationCancellation, force: Bool = false) async throws -> [MigrationPlan] {
        guard let first = values.first else { return values }
        #if MACO_TEST_HOST
        return values // A test-host UI must never benchmark the user's real disks.
        #else
        performanceReport = nil; performanceNotice = nil
        guard values.allSatisfy({ $0.sourceVolumeID == first.sourceVolumeID && $0.targetVolumeID == first.targetVolumeID }) else {
            performanceNotice = L10n.tr("所选项目跨多个磁盘，使用默认策略；可分组后分别测试性能。")
            return values.map { $0.withPerformancePolicy(nil) }
        }
        do {
            let cache = SystemPerformanceCache(defaults: selectionDefaults ?? .standard)
            let report: SystemPerformanceReport
            if !force, let saved = cache.load(source: first.sourceVolumeID, target: first.targetVolumeID) {
                report = saved
                MigrationLog.shared.write("performance.cache_used", fields: ["measuredAt": saved.measuredAt.timeIntervalSince1970])
            } else {
                report = try await engine.assessPerformance(first, cancellation: cancellation) { [weak self] stage in
                    Task { @MainActor in self?.progressState.value = .init(stage: stage) }
                }
                cache.save(report)
            }
            try cancellation.check()
            let bytes = values.reduce(Int64(0)) { sum, value in
                let result = sum.addingReportingOverflow(value.bytes); return result.overflow ? Int64.max : result.partialValue
            }
            let files = values.reduce(0) { sum, value in
                let result = sum.addingReportingOverflow(value.fileCount); return result.overflow ? Int.max : result.partialValue
            }
            let recommendation = MigrationPerformancePlanner.recommend(report, bytes: bytes, files: files,
                availableMemory: try SystemPerformanceProbe.availableMemory())
            performanceReport = report
            performanceNotice = recommendation.reasons.joined(separator: "\n")
            archiveVolume = recommendation.archiveVolume
            MigrationLog.shared.write("performance.strategy", fields: ["archiveThreads": recommendation.policy.limits.archiveThreads,
                "copyWorkers": recommendation.policy.limits.copyWorkers, "cpuCores": recommendation.policy.limits.cpuFraction,
                "memoryBytes": recommendation.policy.limits.memoryBytes, "ioBytesPerSecond": recommendation.policy.limits.bytesPerSecond,
                "archiveMiB": recommendation.archiveVolume.rawValue])
            return values.map { $0.withPerformancePolicy(recommendation.policy, volume: recommendation.archiveVolume) }
        } catch is CancellationError { throw CancellationError() }
        catch {
            performanceNotice = L10n.tr("性能测试未完成，保留默认安全策略。") + "\n" + error.localizedDescription
            MigrationLog.shared.write("performance.fallback", fields: ["message": error.localizedDescription])
            return values.map { $0.withPerformancePolicy(nil) }
        }
        #endif
    }

    func refreshPerformance() {
        guard !isBusy, let plan else { return }
        let values = batchPlans.isEmpty ? [plan] : batchPlans
        isBusy = true; errorMessage = nil
        let cancellation = MigrationCancellation(); self.cancellation = cancellation
        Task {
            defer { isBusy = false; self.cancellation = nil }
            do {
                let tuned = try await tunePerformance(values, cancellation: cancellation, force: true)
                try cancellation.check()
                self.plan = tuned.first; batchPlans = tuned.count > 1 ? tuned : []
                reviewRevision = UUID()
            } catch is CancellationError { }
            catch { errorMessage = error.localizedDescription }
        }
    }

    @Published private(set) var batchStatus: String?
    @Published private(set) var batchCompleted = 0
    @Published private(set) var batchTotal = 0
    @Published private(set) var selectedCandidateIDs: Set<String> = [] { didSet {
        selectionDefaults?.set(Array(selectedCandidateIDs), forKey: "migration_selected_candidates_v1")
    } }
    @Published private(set) var records: [MigrationRecord] = []
    @Published private(set) var isCleaningArchives = false
    @Published private(set) var archiveCleanupStatus: String?
    func cleanFailedArchives() {
        guard !isBusy, !isScanning, !isCleaningArchives else { return }
        isCleaningArchives = true; archiveCleanupStatus = nil
        Task {
            defer { isCleaningArchives = false }
            do {
                var cleaned = 0
                for record in try await engine.history() where record.phase == .rolledBack {
                    if try await engine.cleanFailedResidue(record) { cleaned += 1 }
                }
                records = try await engine.history()
                archiveCleanupStatus = L10n.format("已回收并归档 %d 个失败任务；来源为链接、保留原件或无法确认的任务已跳过。", cleaned)
            } catch { errorMessage = error.localizedDescription }
        }
    }
    @Published private(set) var directoryMapStatus: String?
    @Published private(set) var externalSDKRestore: MigrationRecord?
    @Published private(set) var preparingExternalSDK = false
    @Published private(set) var active: MigrationRecord?
    @Published private(set) var isBusy = false { didSet { if isBusy { stopCapacityUpdates() } else { stopCapacityUpdates(); startCapacityUpdates() } } }
    @Published private(set) var isTransferring = false
    @Published private(set) var taskWindowSessionActive = false
    func setTaskWindowSessionActive(_ active: Bool) { taskWindowSessionActive = active }
    @Published private(set) var isPaused = false
    let processInspection = MigrationProcessInspectionModel()
    func inspectReviewProcesses(source: String, stoppingDeveloperTasks: Bool = false) {
        guard !isBusy, !processInspection.checking else { return }
        if let request = (batchPlans.isEmpty ? plan.map { [$0] } ?? [] : batchPlans).first(where: { $0.request.source.path == source })?.request {
            processInspection.check(request, stoppingDeveloperTasks: stoppingDeveloperTasks); return
        }
        if advanced, let application, let sourceParent, let targetRoot, sourceParent.url.appendingPathComponent(directoryName).path == source {
            processInspection.check(.init(application: application, sourceParent: sourceParent, directoryName: directoryName, targetRoot: targetRoot))
            return
        }
        guard let candidate = selectedCandidates.first(where: { $0.sourcePath == source }),
              let disk = disks.first(where: { $0.id == selectedDiskID }) else { return }
        let url = URL(fileURLWithPath: source, isDirectory: true)
        processInspection.check(.init(application: .init(name: candidate.application.name, bundleIdentifier: candidate.application.bundleIdentifier, path: candidate.application.path),
            sourceParent: .init(path: url.deletingLastPathComponent().path, bookmark: nil), directoryName: url.lastPathComponent,
            targetRoot: .init(path: disk.path, bookmark: nil), profile: candidate.profile), stoppingDeveloperTasks: stoppingDeveloperTasks)
    }
    let progressState = MigrationProgressModel()
    @Published var errorMessage: String? { didSet {
        if let errorMessage { MigrationLog.shared.write("operation.error", fields: ["message": errorMessage]) }
    } }
    @Published private(set) var candidates: [MigrationCandidate] = []
    var inlineProcessNotice: String? {
        guard let errorMessage else { return nil }
        let prefix = L10n.tr(MigrationProcessPolicy.busyMessageKey).components(separatedBy: "%@")[0]
        return errorMessage.contains(prefix) ? errorMessage : nil
    }
    var shouldPresentErrorAlert: Bool { errorMessage != nil && inlineProcessNotice == nil }
    @Published private(set) var focusedCandidateID: String?
    @Published var candidateQuery = ""
    @Published var candidateSortOrder: [KeyPathComparator<MigrationCandidateRowViewModel>] = []
    struct CacheCleanupResult: Identifiable {
        let id = UUID()
        let source: String
        let succeeded: Bool
        let message: String
    }
    @Published private(set) var cacheCleanupResult: CacheCleanupResult?
    func dismissCacheCleanupResult() { cacheCleanupResult = nil }
    @Published private(set) var pendingCacheCleanup: MigrationCandidate?
    @Published private(set) var disks: [MigrationExternalDisk] = []
    @Published private(set) var selectedCandidate: MigrationCandidate?
    @Published var selectedDiskID = "" { didSet { plan = nil } }
    @Published private(set) var isScanning = false
    @Published private(set) var scanError: String?
    @Published var advanced = false { didSet { if advanced != oldValue { clearSelection() } } }
    private let selectionDefaults: UserDefaults?
    private let discovery: MigrationDiscovering
    private let customItems: MigrationCustomItemStore?
    private let authorization: MigrationAuthorizationStore
    private let discoverDisks: () -> [MigrationExternalDisk]
    @Published private(set) var capacityStates: [String: MigrationCapacityState] = [:]
    private let capacityReader: MigrationCapacityReading?
    private let capacityCache: MigrationCapacityCache
    private var capacityTask: Task<Void, Never>?
    private var capacityCancellation: MigrationCancellation?
    private var capacityGeneration = UUID()
    private var capacityVisible = true
    private var reviewPresented = false
    private var capacityForceRefresh = false
    private var didScan = false
    private let engine: MigrationEngine
    private var cancellation: MigrationCancellation?

    init(engine: MigrationEngine? = nil, discovery: MigrationDiscovering? = nil,
         authorization: MigrationAuthorizationStore? = nil, capacityReader: MigrationCapacityReading? = nil,
         capacityCache: MigrationCapacityCache? = nil,
         customItems: MigrationCustomItemStore? = nil,
         discoverDisks: @escaping () -> [MigrationExternalDisk] = { MigrationDiskDiscovery().disks() }) {
        self.selectionDefaults = discovery == nil ? .standard : nil
        self.selectedCandidateIDs = Set(self.selectionDefaults?.stringArray(forKey: "migration_selected_candidates_v1") ?? [])
        self.engine = engine ?? MigrationRuntime.engine
        self.discovery = discovery ?? MigrationApplicationController()
        self.customItems = customItems ?? (discovery == nil ? MigrationCustomItemStore() : nil)
        self.authorization = authorization ?? MigrationAuthorizationStore()
        self.discoverDisks = discoverDisks
        self.capacityReader = capacityReader ?? (discovery == nil ? MigrationCapacityReader() : nil)
        self.capacityCache = capacityCache ?? MigrationCapacityCache()
        self.capacityStates = self.capacityCache.load().mapValues { .init(snapshot: $0, phase: "上次统计") }
        if let data = selectionDefaults?.data(forKey: "migration_batch_queue_v1"),
           let snapshot = try? JSONDecoder().decode(MigrationBatchSnapshot.self, from: data), snapshot.version == 1 {
            let recovered = snapshot.recovered()
            batchQueue = recovered.items; batchPhase = recovered.phase
            batchTotal = batchQueue.count; batchCompleted = batchQueue.filter { $0.state == .completed }.count
        }
        MigrationLog.shared.write("session.started", fields: ["executable": Bundle.main.executableURL?.path ?? "",
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"])
    }

    var projectPolicies: MigrationProjectPolicyStore? { customItems?.policies }
    func projectPolicyChanged() {
        guard canChangeCandidateSelection else { return }
        clearSelection(); scan(forceCapacityRefresh: false)
    }

    func authorizeDisk(_ url: URL) {
        guard !isBusy else { return }
        do { _ = try authorization.authorizeVolumeRoot(url); scan(forceCapacityRefresh: false) }
        catch is CancellationError { }
        catch { errorMessage = error.localizedDescription }
    }

    func updateDirectoryMaps() {
        guard !isBusy else { return }
        do {
            var paths: [String] = []
            for path in Set(records.map { $0.request.targetRoot.path }).sorted() {
                let root = URL(fileURLWithPath: path, isDirectory: true)
                guard let location = authorization.existing(root) else { continue }
                let release = try SecurityScopedMigrationAccess().access(location)
                defer { release() }
                if let url = try MigrationDirectoryMap.write(records: records, target: root) { paths.append(url.path) }
            }
            directoryMapStatus = paths.isEmpty ? L10n.tr("没有可更新的已授权迁移目录。") : L10n.format("目录映射已更新：%@", paths.joined(separator: "\n"))
            MigrationLog.shared.write("directory_map.updated", fields: ["files": paths])
        } catch { errorMessage = error.localizedDescription }
    }

    func scanIfNeeded() { if !didScan { scan(forceCapacityRefresh: false) } }

    func saveDirectoryItem(name: String, path: String, replacingID: String?) throws {
        guard canChangeCandidateSelection, let customItems else { return }
        let replacing = replacingID.flatMap { id in candidates.first { $0.id == id } }
        let source = try customItems.validate(name: name, path: path)
        guard !candidates.contains(where: { $0.sourcePath == source.path && $0.id != replacingID }) else {
            throw MigrationFailure("该数据目录已在项目列表中。")
        }
        let parent = try authorization.authorize(source.deletingLastPathComponent())
        let release = try SecurityScopedMigrationAccess().access(parent)
        defer { release() }
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &directory), directory.boolValue else {
            throw MigrationFailure("请选择存在的数据目录。")
        }
        try customItems.save(name: name, source: source, parent: parent, replacing: replacing)
        stopCapacityUpdates(); clearSelection()
        selectedCandidateIDs = [MigrationProfile.generic.rawValue + ":" + source.path]
        MigrationLog.shared.write("catalog.directory_saved", fields: ["source": source.path, "edited": replacing != nil])
        scan(forceCapacityRefresh: false)
    }

    func isCustomDirectory(_ candidate: MigrationCandidate) -> Bool { candidate.authorizedParent != nil }
    func removeDirectoryItem(_ candidate: MigrationCandidate) {
        guard canChangeCandidateSelection, isCustomDirectory(candidate), let customItems else { return }
        do {
            try customItems.remove(candidate)
            clearSelection(); scan(forceCapacityRefresh: false)
        } catch { errorMessage = error.localizedDescription }
    }

    /// Publish verified terminal results before asynchronous rediscovery returns.
    func applyCandidateOutcome(_ record: MigrationRecord) {
        guard !record.request.profile.usesVendorMigration,
              [.completed, .restored, .rolledBack].contains(record.phase),
              let index = candidates.firstIndex(where: {
                  $0.profile == record.request.profile && $0.sourcePath == record.source.path &&
                  $0.application.bundleIdentifier == record.request.application.bundleIdentifier &&
                  $0.application.path == record.request.application.path
              }) else { return }
        let previous = candidates[index]
        let moved = record.phase == .completed
        let path = moved ? record.destination.path : record.source.path
        let state: MigrationCandidate.State = moved ? .external : .ready
        guard previous.state != state || previous.resolvedDataPath != path else { return }
        candidates[index] = .init(profile: previous.profile, application: previous.application,
            sourcePath: previous.sourcePath, resolvedDataPath: path, state: state,
            estimatedBytes: previous.estimatedBytes, estimateIsPartial: previous.estimateIsPartial, authorizedParent: previous.authorizedParent)
        if moved, let snapshot = capacityStates[previous.id]?.snapshot, snapshot.path == previous.resolvedDataPath {
            // The verified copy has the same contents. Retain its displayed size while
            // marking it due for background refresh at the new location.
            capacityStates[previous.id] = .init(snapshot: .init(path: path, bytes: snapshot.bytes,
                files: snapshot.files, date: .distantPast), phase: "上次统计")
        }
        if moved {
            selectedCandidateIDs.remove(previous.id)
            if selectedCandidate?.id == previous.id { selectedCandidate = nil }
        } else if selectedCandidate?.id == previous.id { selectedCandidate = candidates[index] }
        MigrationLog.shared.write("discovery.outcome_applied", fields: ["source": previous.sourcePath, "state": state.rawValue])
    }

    func scan(forceCapacityRefresh: Bool = true) {
        guard !isBusy, !isScanning else { return }
        stopCapacityUpdates()
        capacityForceRefresh = forceCapacityRefresh
        didScan = true; isScanning = true; scanError = nil
        MigrationLog.shared.write("discovery.started")
        disks = discoverDisks()
        if !disks.contains(where: { $0.id == selectedDiskID }) { selectedDiskID = disks.count == 1 ? disks[0].id : "" }
        Task {
            defer { isScanning = false; startCapacityUpdates() }
            do {
                let automatic = try await discovery.scan()
                candidates = try customItems?.merge(automatic, access: { [authorization] location in
                    try SecurityScopedMigrationAccess().access(authorization.existing(location.url) ?? location)
                }) ?? automatic
                MigrationLog.shared.write("discovery.completed", fields: ["candidates": candidates.map {
                    ["profile": $0.profile.rawValue, "source": $0.sourcePath, "partial": $0.estimateIsPartial,
                     "logicalBytes": $0.estimatedBytes ?? -1] as [String: Any]
                }])
                if let focusedCandidateID, !migrationCandidates.contains(where: { $0.id == focusedCandidateID }) { self.focusedCandidateID = nil }
                let retained = selectedCandidateIDs.intersection(Set(migrationCandidates.map(\.id)))
                if let previous = selectedCandidate {
                    if let updated = candidates.first(where: { retained.contains($0.id) && $0.id == previous.id && $0.state == .ready }), updated.application == previous.application {
                        self.selectedCandidate = updated
                    } else if let next = candidates.first(where: { retained.contains($0.id) && $0.state == .ready }) {
                        selectAfterScan(next)
                    } else { clearSelection() }
                }
                if selectedCandidate == nil, let next = candidates.first(where: { retained.contains($0.id) && $0.state == .ready }) { selectAfterScan(next) }
                selectedCandidateIDs = retained

            } catch { scanError = error.localizedDescription; MigrationLog.shared.write("discovery.error", fields: ["message": error.localizedDescription]) }
        }
    }

    func setCapacityVisible(_ visible: Bool) {
        capacityVisible = visible
        if visible { startCapacityUpdates() } else { stopCapacityUpdates() }
    }

    func setReviewPresented(_ presented: Bool) {
        reviewPresented = presented
        if presented { stopCapacityUpdates() } else { startCapacityUpdates() }
    }

    private func stopCapacityUpdates() {
        capacityGeneration = UUID()
        capacityCancellation?.cancel(); capacityCancellation = nil
        capacityTask?.cancel(); capacityTask = nil
        for id in Array(capacityStates.keys) where ["统计中", "等待系统资源"].contains(capacityStates[id]?.phase ?? "") {
            capacityStates[id]?.phase = capacityStates[id]?.snapshot == nil ? "等待统计" : "上次统计"
        }
    }

    private func startCapacityUpdates() {
        guard capacityVisible, !reviewPresented, !isBusy, !isScanning, capacityTask == nil, let reader = capacityReader else { return }
        let generation = UUID(); capacityGeneration = generation
        capacityTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, capacityGeneration == generation {
                // One reader only. Migrations cancel this work and retain any last full value.
                let force = capacityForceRefresh; capacityForceRefresh = false
                var queue = candidates.filter { $0.state != .unavailable }.sorted {
                    if ($0.id == selectedCandidate?.id) != ($1.id == selectedCandidate?.id) { return $0.id == selectedCandidate?.id }
                    return (capacityStates[$0.id]?.snapshot?.date ?? .distantPast) < (capacityStates[$1.id]?.snapshot?.date ?? .distantPast)
                }
                while !queue.isEmpty {
                    // Re-evaluate priority between jobs so a newly selected row does not wait
                    // behind the original snapshot of every other candidate.
                    let index = queue.firstIndex(where: { $0.id == focusedCandidateID }) ?? queue.startIndex
                    let candidate = queue.remove(at: index)
                    guard !Task.isCancelled, capacityGeneration == generation else { return }
                    if !force, let snapshot = capacityStates[candidate.id]?.snapshot, snapshot.path == candidate.resolvedDataPath,
                       Date().timeIntervalSince(snapshot.date) < 60 {
                        capacityStates[candidate.id]?.phase = "已更新"; continue
                    }
                    var state = capacityStates[candidate.id] ?? .init()
                    if state.snapshot?.path != candidate.resolvedDataPath { state.snapshot = nil }
                    state.phase = "统计中"; state.bytes = 0; state.files = 0; state.error = nil
                    capacityStates[candidate.id] = state
                    let cancellation = MigrationCancellation(); capacityCancellation = cancellation
                    MigrationLog.shared.write("capacity.started", fields: ["source": candidate.sourcePath])
                    do {
                        let snapshot = try await reader.measure(candidate, cancellation: cancellation, progress: { [weak self] bytes, files in
                            Task { @MainActor in
                                guard let self, self.capacityGeneration == generation else { return }
                                self.capacityStates[candidate.id]?.bytes = bytes
                                self.capacityStates[candidate.id]?.files = files
                            }
                        }, waiting: { [weak self] waiting in
                            Task { @MainActor in
                                guard let self, self.capacityGeneration == generation else { return }
                                self.capacityStates[candidate.id]?.phase = waiting ? "等待系统资源" : "统计中"
                            }
                        })
                        guard capacityGeneration == generation, !Task.isCancelled else { return }
                        capacityStates[candidate.id] = .init(snapshot: snapshot, phase: "已更新")
                        capacityCache.save(capacityStates)
                        MigrationLog.shared.write("capacity.completed", fields: ["source": candidate.sourcePath, "logicalBytes": snapshot.bytes, "files": snapshot.files])
                    } catch {
                        guard capacityGeneration == generation, !Task.isCancelled else { return }
                        capacityStates[candidate.id]?.phase = "统计未完成"
                        capacityStates[candidate.id]?.error = error.localizedDescription
                        MigrationLog.shared.write("capacity.error", fields: ["source": candidate.sourcePath, "message": error.localizedDescription])
                    }
                }
                do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
            }
        }
    }

    private func updatePreflightCapacity(_ request: MigrationRequest, progress: MigrationWorkProgress) {
        guard progress.stage == "正在扫描数据", let candidate = candidates.first(where: { $0.sourcePath == request.source.path }) else { return }
        var state = capacityStates[candidate.id] ?? .init()
        if state.snapshot?.path != candidate.resolvedDataPath { state.snapshot = nil }
        state.bytes = progress.completedBytes; state.files = progress.completedFiles
        state.phase = progress.waitingForResources ? "等待系统资源" : "统计中"; state.error = nil
        capacityStates[candidate.id] = state
    }

    var canChangeCandidateSelection: Bool { !isBusy && !isScanning && !isCleaningArchives && !taskWindowSessionActive }
    var migrationCandidates: [MigrationCandidate] { MigrationCandidateGrouping.projects(candidates, records: records) }
    var candidateRows: [MigrationCandidateRowViewModel] {
        let rows = migrationCandidates.map { MigrationCandidateRowViewModel($0, capacity: capacityStates[$0.id]) }.filter { $0.matches(candidateQuery) }
        return candidateSortOrder.isEmpty ? rows : rows.sorted(using: candidateSortOrder)
    }
    var selectedCandidates: [MigrationCandidate] { migrationCandidates.filter { selectedCandidateIDs.contains($0.id) && $0.state == .ready } }
    var cleanableCandidateRows: [MigrationCandidateRowViewModel] {
        candidates.map { MigrationCandidateRowViewModel($0, capacity: capacityStates[$0.id]) }
            .filter(\.canClearCache)
    }
    var visibleBatchCandidates: [MigrationCandidate] {
        let ids = Set(candidateRows.map(\.id))
        return migrationCandidates.filter { ids.contains($0.id) && $0.state == .ready }
    }
    func selectAllVisibleCandidates() {
        setCandidateTableSelection(Set(visibleBatchCandidates.map(\.id)).union(selectedCandidateIDs))
    }
    func toggleBatchCandidate(_ id: String, selected: Bool) {
        guard let candidate = migrationCandidates.first(where: { $0.id == id }), candidate.state == .ready else { return }
        var ids = selectedCandidateIDs
        if selected { ids.insert(id) } else { ids.remove(id) }
        setCandidateTableSelection(ids)
    }
    func clearCandidateSelection() { guard canChangeCandidateSelection else { return }; clearSelection() }
    var candidateTableSelectionIDs: Set<String> { selectedCandidateIDs.intersection(Set(candidateRows.map(\.id))) }
    func setCandidateTableSelection(_ ids: Set<String>) {
        guard canChangeCandidateSelection else { return }
        let visible = Set(candidateRows.map(\.id))
        let combined = ids.union(selectedCandidateIDs.subtracting(visible))
        guard combined != selectedCandidateIDs else { return }
        let newlySelected = combined.subtracting(selectedCandidateIDs)
        let focused = candidates.first { newlySelected.contains($0.id) } ?? candidates.first { combined.contains($0.id) }
        let primary = candidates.first { combined.contains($0.id) && $0.state == .ready }
        if let primary { select(primary) } else { clearSelection() }
        selectedCandidateIDs = combined
        if candidates.contains(where: { combined.contains($0.id) && $0.profile.isAppleDevelopment }) { transferMethod = .direct }
        focusedCandidateID = focused?.id
        plan = nil; batchStatus = nil
    }
    var candidateTableSelectionID: String? {
        candidateRows.contains(where: { $0.id == focusedCandidateID }) ? focusedCandidateID : nil
    }
    var focusedCandidateRow: MigrationCandidateRowViewModel? {
        candidates.first { $0.id == focusedCandidateID }.map { MigrationCandidateRowViewModel($0, capacity: capacityStates[$0.id]) }
    }
    func focusCandidate(_ id: String?) {
        guard canChangeCandidateSelection else { return }
        // Native tables deselect rows hidden by filtering; that must not discard a prepared source.
        if id == nil, let row = focusedCandidateRow, !row.matches(candidateQuery) { return }
        guard let id, let candidate = candidates.first(where: { $0.id == id }) else { clearSelection(); return }
        if focusedCandidateID == id, candidate.state != .ready || selectedCandidate?.id == id { return }
        if candidate.state == .ready { select(candidate) }
        else { clearSelection(); focusedCandidateID = id }
    }
    func copyCacheCleanupCommand(_ id: String) {
        guard let candidate = candidates.first(where: { $0.id == id }),
              let command = MigrationCleanupCommand.script(for: candidate) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        MigrationLog.shared.write("cache_cleanup.command_copied", fields: ["source": candidate.sourcePath])
    }
    func requestCacheCleanup(_ id: String) {
        guard canChangeCandidateSelection, let candidate = candidates.first(where: { $0.id == id }),
              MigrationCandidateRowViewModel(candidate).canClearCache else { return }
        pendingCacheCleanup = candidate
        MigrationLog.shared.write("cache_cleanup.confirmation_requested", fields: ["source": candidate.sourcePath])
    }
    func cancelCacheCleanup() {
        if let pendingCacheCleanup { MigrationLog.shared.write("cache_cleanup.confirmation_cancelled", fields: ["source": pendingCacheCleanup.sourcePath]) }
        pendingCacheCleanup = nil
    }
    func confirmCacheCleanup() {
        guard let pending = pendingCacheCleanup else { return }
        pendingCacheCleanup = nil
        guard canChangeCandidateSelection, let candidate = candidates.first(where: { $0.id == pending.id }),
              MigrationCandidateRowViewModel(candidate).canClearCache else { return }
        clearCache(candidate)
    }
    var cacheCleanupConfirmationMessage: String {
        (pendingCacheCleanup?.sourcePath ?? "") + "\n" + L10n.tr("不备份、不迁移、不放入废纸篓。仅删除此项目的可重建缓存，后续使用需要网络重新下载或重新构建。已安装版本、SDK、模型和源代码不属于此操作。优先调用工具自带的清理命令；只有没有对应命令的缓存项才直接删除。命令失败时停止，不自动改用删除。npm 的日志及其他自定义文件会保留。")
    }

    func select(_ candidate: MigrationCandidate) {
        guard canChangeCandidateSelection, candidate.state == .ready else { return }
        if advanced { advanced = false }
        MigrationLog.shared.write("selection", fields: ["profile": candidate.profile.rawValue, "source": candidate.sourcePath])
        selectedCandidate = candidate; focusedCandidateID = candidate.id; selectedCandidateIDs = [candidate.id]
        transferMethod = candidate.profile.recommendedTransferMethod
        application = MigrationApplication(name: candidate.application.name, bundleIdentifier: candidate.application.bundleIdentifier, path: candidate.application.path)
        let source = URL(fileURLWithPath: candidate.sourcePath, isDirectory: true)
        sourceParent = MigrationLocation(path: source.deletingLastPathComponent().path, bookmark: nil)
        directoryName = source.lastPathComponent
        plan = nil
    }

    private func selectAfterScan(_ candidate: MigrationCandidate) {
        if selectedCandidate?.id != candidate.id { transferMethod = candidate.profile.recommendedTransferMethod }
        selectedCandidate = candidate; focusedCandidateID = candidate.id
        application = .init(name: candidate.application.name, bundleIdentifier: candidate.application.bundleIdentifier, path: candidate.application.path)
        let source = URL(fileURLWithPath: candidate.sourcePath)
        sourceParent = .init(path: source.deletingLastPathComponent().path, bookmark: nil)
        directoryName = source.lastPathComponent; plan = nil
    }

    private func clearSelection() {
        selectedCandidateIDs = []
        selectedCandidate = nil; focusedCandidateID = nil; application = nil; sourceParent = nil; targetRoot = nil
        directories = []; directoryName = ""; plan = nil
    }

    func chooseApplication() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.prompt = L10n.tr("选择应用")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { application = try MigrationApplicationController.inspect(url); plan = nil }
        catch { errorMessage = error.localizedDescription }
    }

    func chooseSourceParent() {
        guard let url = chooseDirectory(message: "选择数据文件夹的上一级目录，以授权切换原路径。") else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let location = try SecurityScopedMigrationAccess.location(url)
            let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
                .filter { item in
                    let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    return values.isDirectory == true && values.isSymbolicLink != true && item.pathExtension.lowercased() != "app"
                }.map(\.lastPathComponent).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            sourceParent = location
            directories = children
            directoryName = ""
            plan = nil
        } catch { errorMessage = error.localizedDescription }
    }

    func chooseTarget() {
        guard let url = chooseDirectory(message: "选择外置磁盘上的目标目录，迁移数据与备份将保存在该目录中。") else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do { targetRoot = try SecurityScopedMigrationAccess.location(url); plan = nil }
        catch { errorMessage = error.localizedDescription }
    }

    var canPrepare: Bool {
        guard !isBusy, !isScanning else { return false }
        if advanced { return application != nil && sourceParent != nil && targetRoot != nil && !directoryName.isEmpty }
        return !selectedCandidates.isEmpty && disks.contains(where: { $0.id == selectedDiskID && $0.supportsMigration })
    }

    func prepare(commonOnly: Bool = false) {
        guard canPrepare else { return }
        // A deliberate full recheck invalidates prior approval even if authorization is cancelled.
        plan = nil
        if !advanced && selectedCandidates.count > 1 { prepareBatch(commonOnly: commonOnly); return }
        batchQueue = []; batchPhase = .finished
        batchTotal = 0; batchCompleted = 0; batchStatus = nil
        do {
            let profile: MigrationProfile
            if advanced { profile = .generic }
            else {
                guard let selectedCandidate, let disk = disks.first(where: { $0.id == selectedDiskID }) else { return }
                profile = selectedCandidate.profile
                let source = URL(fileURLWithPath: selectedCandidate.sourcePath, isDirectory: true)
                sourceParent = try authorization.authorize(source.deletingLastPathComponent())
                targetRoot = try authorization.authorize(URL(fileURLWithPath: disk.path, isDirectory: true))
            }
            guard let application, let sourceParent, let targetRoot else { return }
            isBusy = true; isPaused = false; errorMessage = nil; plan = nil; active = nil; progressState.value = nil
            let cancellation = MigrationCancellation()
            self.cancellation = cancellation
            let request = MigrationRequest(application: application, sourceParent: sourceParent, directoryName: directoryName, targetRoot: targetRoot, profile: profile, transferMethod: commonOnly ? .direct : transferMethod, archiveVolume: archiveVolume)
            Task {
                defer { isBusy = false; isPaused = false; self.cancellation = nil }
                do {
                    MigrationLog.shared.write("preflight.started", fields: ["source": request.source.path, "target": request.targetRoot.path, "method": request.transferMethod.rawValue])
                    plan = try await engine.prepare(request, cancellation: cancellation) { [weak self] value in
                        Task { @MainActor in self?.progressState.value = value; self?.updatePreflightCapacity(request, progress: value) }
                        MigrationLog.shared.write("preflight.progress", fields: ["stage": value.stage, "bytes": value.completedBytes, "files": value.completedFiles, "waiting": value.waitingForResources])
                    }
                    if let value = plan { plan = try await tunePerformance([value], cancellation: cancellation).first }
                    if let plan {
                        if let candidate = self.selectedCandidate, candidate.sourcePath == request.source.path {
                            capacityStates[candidate.id] = .init(snapshot: .init(path: candidate.resolvedDataPath, bytes: plan.bytes, files: plan.fileCount, date: Date()), phase: "已更新")
                            capacityCache.save(capacityStates)
                        }
                        MigrationLog.shared.write("preflight.completed", fields: ["logicalBytes": plan.bytes, "allocatedBytes": plan.allocatedBytes, "files": plan.fileCount, "targetRequiredBytes": plan.requiredBytes])
                        reviewRevision = UUID()
                    }
                }
                catch is CancellationError { }
                catch { errorMessage = error.localizedDescription }
            }
        } catch is CancellationError { }
        catch { errorMessage = error.localizedDescription }
    }

    private func prepareBatch(commonOnly: Bool) {
        guard let disk = disks.first(where: { $0.id == selectedDiskID }) else { return }
        let selected = selectedCandidates
        batchQueue = []; batchPhase = .finished
        do {
            let target = try authorization.authorize(URL(fileURLWithPath: disk.path, isDirectory: true))
            var requests: [MigrationRequest] = []
            for candidate in selected {
                let source = URL(fileURLWithPath: candidate.sourcePath, isDirectory: true)
                let parent = try authorization.authorize(source.deletingLastPathComponent())
                requests.append(.init(application: .init(name: candidate.application.name, bundleIdentifier: candidate.application.bundleIdentifier, path: candidate.application.path),
                                      sourceParent: parent, directoryName: source.lastPathComponent, targetRoot: target,
                                      profile: candidate.profile, transferMethod: commonOnly ? .direct : transferMethod, archiveVolume: archiveVolume))
            }
            // A nested pair would change the child's source when its parent switches to a link.
            for (index, request) in requests.enumerated() {
                guard !requests.enumerated().contains(where: { $0.offset != index && request.source.path.hasPrefix($0.element.source.path + "/") }) else {
                    throw MigrationFailure("所选目录存在包含关系，请分别迁移。")
                }
            }
            batchQueue = selected.map { candidate in
                .init(id: candidate.id, title: candidate.title, source: candidate.sourcePath,
                    logicalBytes: capacityStates[candidate.id]?.snapshot?.bytes ?? candidate.estimatedBytes, capacityEstimated: true)
            }
            batchPhase = .checking; batchCompleted = 0; batchTotal = selected.count
            isBusy = true; isPaused = false; errorMessage = nil; plan = nil; active = nil; progressState.value = nil
            let cancellation = MigrationCancellation(); self.cancellation = cancellation
            Task {
                var checkingIndex = 0
                defer { isBusy = false; isPaused = false; self.cancellation = nil }
                do {
                    var plans: [MigrationPlan] = []
                    var required: Int64 = 0
                    for (index, request) in requests.enumerated() {
                        checkingIndex = index
                        try cancellation.check()
                        batchQueue[index].state = .checking
                        progressState.value = nil
                        batchStatus = L10n.format("检查方案 %d/%d：%@", index + 1, requests.count, L10n.tr(request.profile.titleKey))
                        let result = try await engine.prepare(request, cancellation: cancellation) { [weak self] value in
                            Task { @MainActor in self?.progressState.value = value; self?.updatePreflightCapacity(request, progress: value) }
                        }
                        let sum = required.addingReportingOverflow(result.requiredBytes)
                        guard !sum.overflow, sum.partialValue <= disk.available else { throw MigrationFailure("外置磁盘可用空间不足以容纳所选项目的全部数据、备份与预留空间。") }
                        required = sum.partialValue; plans.append(result)
                        batchQueue[index].state = .ready
                        batchQueue[index].logicalBytes = result.bytes; batchQueue[index].capacityEstimated = false
                        if let candidate = selected.first(where: { $0.sourcePath == request.source.path }) {
                            capacityStates[candidate.id] = .init(snapshot: .init(path: candidate.resolvedDataPath, bytes: result.bytes, files: result.fileCount, date: Date()), phase: "已更新")
                            capacityCache.save(capacityStates)
                        }
                    }
                    plans = try await tunePerformance(plans, cancellation: cancellation)
                    plan = plans.first; batchPlans = plans; batchPhase = .prepared
                    reviewRevision = UUID()
                    batchStatus = L10n.format("已准备 %d 个项目；按顺序迁移，失败或取消时停止后续项目。", plans.count)
                    MigrationLog.shared.write("batch.prepared", fields: ["count": plans.count, "requiredBytes": required])
                } catch {
                    batchQueue[checkingIndex].state = error is CancellationError ? .cancelled : .failed
                    batchQueue[checkingIndex].message = error.localizedDescription
                    batchPhase = .finished
                    errorMessage = error is CancellationError ? L10n.tr("批量方案检查已取消。") : error.localizedDescription
                    batchStatus = errorMessage
                }
            }
        } catch is CancellationError { }
        catch { errorMessage = error.localizedDescription }
    }

    private func migrateBatch(_ plans: [MigrationPlan]) {
        batchQueue = plans.map { item in
            .init(id: item.request.profile.rawValue + ":" + item.request.source.path,
                  title: candidates.first { $0.sourcePath == item.request.source.path }?.title ?? item.request.application.name,
                  source: item.request.source.path, logicalBytes: item.bytes, capacityEstimated: false)
        }
        batchPhase = .migrating; batchCompleted = 0; batchTotal = plans.count
        isTransferring = true
        isBusy = true; isPaused = false; errorMessage = nil; active = nil; plan = nil; progressState.value = nil
        let cancellation = MigrationCancellation(); self.cancellation = cancellation
        Task {
            for (index, item) in plans.enumerated() {
                do {
                    try cancellation.check()
                    active = nil; progressState.value = nil
                    batchQueue[index].state = .running
                    batchStatus = L10n.format("迁移 %d/%d：%@", index + 1, plans.count, batchQueue[index].title)
                    MigrationLog.shared.write("batch.item_started", fields: ["index": index + 1, "count": plans.count, "source": item.request.source.path])
                    let progress: MigrationEngine.Progress = { [weak self] record in
                        Task { @MainActor in
                            guard let self, self.batchQueue.indices.contains(index), self.batchQueue[index].state == .running else { return }
                            self.active = record; self.progressState.value = record.workProgress
                            if self.batchQueue[index].recordID != record.id { self.batchQueue[index].recordID = record.id }
                            if let bytes = record.sourceBytes, self.batchQueue[index].logicalBytes != bytes { self.batchQueue[index].logicalBytes = bytes }
                        }
                    }
                    let record = try await (item.request.profile.usesVendorMigration
                        ? engine.backupDocker(item, cancellation: cancellation, progress: progress)
                        : engine.migrate(item, cancellation: cancellation, progress: progress))
                    active = record; progressState.value = record.workProgress
                    applyCandidateOutcome(record)
                    batchQueue[index].finish(record)
                    MigrationLog.shared.write("batch.item_finished", fields: ["source": item.request.source.path, "state": batchQueue[index].state.rawValue, "id": record.id.uuidString])
                    guard batchQueue[index].state == .completed else {
                        errorMessage = batchQueue[index].message
                        break
                    }
                    batchCompleted += 1
                    selectedCandidateIDs.remove(item.request.profile.rawValue + ":" + item.request.source.path)
                } catch {
                    let message = error is CancellationError ? L10n.tr("迁移已取消。") : error.localizedDescription
                    batchQueue[index].state = error is CancellationError ? .cancelled : .failed
                    batchQueue[index].message = message; errorMessage = message
                    MigrationLog.shared.write("batch.item_stopped", fields: ["source": item.request.source.path, "message": message])
                    break
                }
            }
            batchPhase = .finished
            batchStatus = L10n.format("批次已完成 %d/%d 个项目；需处理的项目见队列，其余待执行项目尚未开始。", batchCompleted, plans.count)
            MigrationLog.shared.write("batch.finished", fields: ["completed": batchCompleted, "count": plans.count])
            self.cancellation = nil; isPaused = false; isBusy = false; isTransferring = false
            scan(forceCapacityRefresh: false); refreshHistory()
        }
    }

    func clearCache(_ candidate: MigrationCandidate) {
        guard !isBusy, !isScanning, candidate.state == .ready, candidate.profile.rebuildableCachePaths != nil else { return }
        batchQueue = []; batchPhase = .finished
        batchTotal = 0; batchCompleted = 0; batchStatus = nil
        cacheCleanupResult = nil
        do {
            let source = URL(fileURLWithPath: candidate.sourcePath, isDirectory: true)
            let parent = try authorization.authorize(source.deletingLastPathComponent())
            let request = MigrationRequest(application: .init(name: candidate.application.name, bundleIdentifier: candidate.application.bundleIdentifier,
                                                              path: candidate.application.path), sourceParent: parent,
                                           directoryName: source.lastPathComponent, targetRoot: parent, profile: candidate.profile)
            isBusy = true; isPaused = false; errorMessage = nil; plan = nil; active = nil; progressState.value = nil
            let cancellation = MigrationCancellation(); self.cancellation = cancellation
            Task {
                do {
                    try await engine.clearRebuildableCache(request, cancellation: cancellation) { [weak self] value in
                        Task { @MainActor in self?.progressState.value = value }
                    }
                    cacheCleanupResult = .init(source: candidate.sourcePath, succeeded: true,
                        message: L10n.tr("可重建缓存清理已完成。实际释放空间以重新扫描和系统磁盘可用空间为准。"))
                } catch {
                    cacheCleanupResult = .init(source: candidate.sourcePath, succeeded: false, message: error.localizedDescription)
                }
                isBusy = false; isPaused = false; self.cancellation = nil; scan()
            }
        } catch is CancellationError { }
        catch { cacheCleanupResult = .init(source: candidate.sourcePath, succeeded: false, message: error.localizedDescription) }
    }

    var reviewItems: [MigrationReviewItem] {
        let values = batchPlans.isEmpty ? plan.map { [$0] } ?? [] : batchPlans
        return values.map(MigrationReviewItem.init(plan:))
    }
    var reviewDraftItems: [MigrationReviewItem] {
        if !reviewItems.isEmpty { return reviewItems }
        if advanced, let application, let sourceParent, let targetRoot, !directoryName.isEmpty {
            return [.init(application: application.name, title: L10n.tr(MigrationProfile.generic.titleKey),
                source: sourceParent.url.appendingPathComponent(directoryName).path, target: targetRoot.path,
                bytes: 0, allocatedBytes: 0, requiredBytes: 0, files: 0, ignoredMetadata: 0,
                method: transferMethod, archiveVolume: archiveVolume, vendorOnly: false, applicationValidation: false, capacityKnown: false)]
        }
        guard let disk = disks.first(where: { $0.id == selectedDiskID }) else { return [] }
        return selectedCandidates.map { candidate in
            let estimate = capacityStates[candidate.id]?.snapshot?.bytes ?? candidate.estimatedBytes
            return .init(application: candidate.application.name, title: candidate.title, source: candidate.sourcePath,
                target: disk.path, bytes: estimate ?? 0, allocatedBytes: 0, requiredBytes: 0, files: 0, ignoredMetadata: 0,
                method: transferMethod, archiveVolume: archiveVolume, vendorOnly: candidate.profile.usesVendorMigration,
                applicationValidation: candidate.profile.requiresApplicationValidation, capacityKnown: estimate != nil, capacityEstimated: true, appleDevelopment: candidate.profile.isAppleDevelopment)
        }
    }

    func updateTransfer(method: MigrationTransferMethod, volume: MigrationArchiveVolume) {
        guard !isBusy, let plan else { return }
        let originals = batchPlans.isEmpty ? [plan] : batchPlans
        transferMethod = method; archiveVolume = volume; reviewRevision = nil
        isBusy = true; errorMessage = nil; progressState.value = nil
        let cancellation = MigrationCancellation(); self.cancellation = cancellation
        Task {
            defer { isBusy = false; self.cancellation = nil }
            do {
                let values = try await engine.updateTransfer(originals, method: method, archiveVolume: volume, cancellation: cancellation) { [weak self] value in
                    Task { @MainActor in self?.progressState.value = value }
                }
                try cancellation.check()
                guard self.plan?.request == plan.request, transferMethod == method, archiveVolume == volume else { return }
                self.plan = values.first
                batchPlans = values.count > 1 ? values : []
                reviewRevision = UUID()
            } catch is CancellationError { }
            catch { errorMessage = error.localizedDescription }
        }
    }
    @discardableResult
    func startReviewedMigration(revision: UUID) -> Bool {
        guard reviewRevision == revision, !isBusy, let plan,
              plan.request.transferMethod == transferMethod,
              plan.request.archiveVolume == archiveVolume else { return false }
        MigrationLog.shared.write("migration.review_confirmed", fields: ["revision": revision.uuidString, "count": reviewItems.count])
        migrate()
        return true
    }
    func migrate() {
        guard let plan, !isBusy else { return }
        if batchPlans.count > 1 { migrateBatch(batchPlans); return }
        perform { engine, cancellation, progress in
            if plan.request.profile.usesVendorMigration {
                return try await engine.backupDocker(plan, cancellation: cancellation, progress: progress)
            }
            return try await engine.migrate(plan, cancellation: cancellation, progress: progress)
        }
    }

    func resume(_ record: MigrationRecord) {
        guard !isBusy else { return }
        perform(record: record) { engine, cancellation, progress in
            try await engine.resume(record, cancellation: cancellation, progress: progress)
        }
    }

    func prepareExternalSDKRestore(_ candidate: MigrationCandidate) {
        guard !isBusy, !preparingExternalSDK, candidate.profile == .androidSDK, candidate.state == .external else { return }
        preparingExternalSDK = true
        Task {
            defer { preparingExternalSDK = false }
            do {
                let home = MigrationCatalog.home
                let homeAccess = try authorization.authorize(home)
                let release = try SecurityScopedMigrationAccess().access(homeAccess)
                defer { release() }
                let parentURL = home.appendingPathComponent("Library/Android", isDirectory: true)
                try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
                let parent = try authorization.authorize(parentURL)
                let externalURL = URL(fileURLWithPath: candidate.sourcePath, isDirectory: true)
                let external = try authorization.authorize(externalURL)
                let target = try authorization.authorize(MigrationAuthorizationStore.volumeRoot(for: externalURL))
                externalSDKRestore = try await engine.registerExternalSDK(external, parent: parent, target: target,
                    configurationHome: homeAccess, application: .init(name: candidate.application.name, bundleIdentifier: candidate.application.bundleIdentifier, path: candidate.application.path))
                refreshHistory()
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func stopExternalSDKADB(_ record: MigrationRecord) async throws { try await engine.stopExternalSDKADB(record) }

    func inspectRestore(_ record: MigrationRecord, cancellation: MigrationCancellation, progress: @escaping MigrationEngine.Progress = { _ in }) async throws -> MigrationRestorePlan {
        try await engine.inspectRestore(record, cancellation: cancellation, progress: progress)
    }

    func restore(_ record: MigrationRecord) {
        guard !isBusy else { return }
        perform(record: record) { engine, cancellation, progress in
            try await engine.restore(record, cancellation: cancellation, progress: progress)
        }
    }

    func confirmApplicationValidation(_ record: MigrationRecord) {
        guard !isBusy else { return }
        perform(record: record) { engine, cancellation, progress in
            try await engine.confirmApplicationValidation(record, cancellation: cancellation, progress: progress)
        }
    }

    /// Viewing a saved result never resumes migration or approves deletion.
    func showResult(_ record: MigrationRecord) {
        guard !isBusy else { return }
        active = record; errorMessage = nil; progressState.value = record.workProgress
    }

    func recover(_ record: MigrationRecord) {
        guard !isBusy else { return }
        perform(record: record, allowsCancellation: false) { engine, _, progress in try await engine.recover(record, progress: progress) }
    }

    var canPause: Bool { cancellation != nil && isBusy }
    func togglePause() {
        guard let cancellation else { return }
        isPaused.toggle()
        MigrationLog.shared.write(isPaused ? "operation.pause_requested" : "operation.resumed")
        cancellation.setPaused(isPaused)
    }

    var canCancel: Bool { cancellation != nil }
    func cancel() { MigrationLog.shared.write("operation.cancel_requested"); cancellation?.cancel(); isPaused = false }

    func openLog() {
        if MigrationLog.shared.write("log.opened") { NSWorkspace.shared.activateFileViewerSelecting([MigrationLog.shared.url]) }
        else { errorMessage = L10n.tr("无法写入操作日志，请检查内置磁盘剩余空间。") }
    }

    func refreshHistory() {
        MigrationLog.shared.write("history.refresh")
        Task {
            do { records = try await engine.history() }
            catch { errorMessage = error.localizedDescription }
        }
    }

    private func perform(record: MigrationRecord? = nil, allowsCancellation: Bool = true, _ operation: @escaping (MigrationEngine, MigrationCancellation, @escaping MigrationEngine.Progress) async throws -> MigrationRecord) {
        batchQueue = []; batchPhase = .finished
        batchTotal = 0; batchCompleted = 0; batchStatus = nil
        MigrationLog.shared.write("operation.started")
        isTransferring = true
        isBusy = true; isPaused = false; errorMessage = nil; active = record; plan = nil; progressState.value = nil
        let cancellation = MigrationCancellation()
        self.cancellation = allowsCancellation ? cancellation : nil
        Task {
            do {
                active = try await operation(engine, cancellation) { [weak self] record in
                    Task { @MainActor in
                        guard let self else { return }
                        if self.active?.id != record.id || self.active?.phase != record.phase || self.active?.message != record.message || self.active?.originalRemoved != record.originalRemoved || self.active?.originalCleanupStarted != record.originalCleanupStarted || self.active?.awaitingApplicationValidation != record.awaitingApplicationValidation {
                            self.active = record
                        }
                        if let value = record.workProgress { self.progressState.value = value }
                    }
                }
                if let active { applyCandidateOutcome(active) }
            } catch { errorMessage = error is CancellationError ? L10n.tr("迁移已取消。") : error.localizedDescription }
            MigrationLog.shared.write("operation.finished", fields: ["success": errorMessage == nil])
            self.cancellation = nil
            isBusy = false; isPaused = false; isTransferring = false
            scan(forceCapacityRefresh: false)
            do { records = try await engine.history() }
            catch { errorMessage = error.localizedDescription }
        }
    }

    func openDocker(_ record: MigrationRecord) {
        guard allowsApplicationLaunch, record.request.profile == .dockerDesktop else { return }
        do {
            _ = try MigrationApplicationController.inspect(URL(fileURLWithPath: record.request.application.path), profile: .dockerDesktop)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: record.request.application.path), configuration: configuration) { [weak self] _, error in
                if let error { Task { @MainActor in self?.errorMessage = error.localizedDescription } }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func reopenApplication(_ record: MigrationRecord) {
        guard allowsApplicationLaunch, record.phase == .completed, !record.request.application.path.isEmpty else { return }
        do {
            _ = try MigrationApplicationController.inspect(URL(fileURLWithPath: record.request.application.path), profile: record.request.profile)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: record.request.application.path), configuration: configuration) { [weak self] _, error in
                if let error { Task { @MainActor in self?.errorMessage = error.localizedDescription } }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func openFreshTerminal(_ record: MigrationRecord) {
        guard allowsApplicationLaunch, record.phase == .completed, let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        do {
            let release = try SecurityScopedMigrationAccess().access(record.request.sourceParent)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.open([record.request.sourceParent.url], withApplicationAt: terminal, configuration: configuration) { [weak self] _, error in
                release()
                if let error { Task { @MainActor in self?.errorMessage = error.localizedDescription } }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    private var allowsApplicationLaunch: Bool {
        #if MACO_TEST_HOST
        return false
        #else
        return ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1"
        #endif
    }

    func copyDockerDestination(_ record: MigrationRecord) {
        guard record.request.profile == .dockerDesktop else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(record.destination.path, forType: .string)
    }

    private func chooseDirectory(message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true; panel.showsHiddenFiles = true
        panel.message = L10n.tr(message)
        return panel.runModal() == .OK ? panel.url : nil
    }
}
