import XCTest
import SwiftUI
import AppKit
@testable import Maco

final class MigrationWorkflowTests: XCTestCase {
    func testLegacySnapshotUsesSerialDependenciesAndCurrentFraction() throws {
        let data = Data(#"{"stage":"copy","stageIndex":1,"stages":["scan","copy","verify"],"completedBytes":50,"totalBytes":100,"completedFiles":0,"waitingForResources":false}"#.utf8)
        let value = try JSONDecoder().decode(MigrationWorkProgress.self, from: data)
        XCTAssertNil(value.workflow)
        let graph = try XCTUnwrap(value.resolvedWorkflow)
        XCTAssertEqual(try graph.layers().map { $0.map(\.id) }, [["stage-0"], ["stage-1"], ["stage-2"]])
        XCTAssertEqual(graph.nodes.map(\.status), [.completed, .running, .pending])
        XCTAssertEqual(graph.nodes[1].fraction, 0.5)
        XCTAssertEqual(graph.displaying(showCompleted: false, paused: false).nodes.first?.dependencies, [])
        XCTAssertEqual(graph.displaying(showCompleted: false, paused: true).nodes.first?.status, .paused)
        XCTAssertEqual(graph.remainingCount, 2)
    }
    func testParallelBranchesJoinOnlyAfterBothDependencies() throws {
        let graph = MigrationWorkflow(nodes: [
            .init(id: "scan", title: "Scan", status: .completed),
            .init(id: "one", title: "One", dependencies: ["scan"], status: .running, fraction: 0.3),
            .init(id: "two", title: "Two", dependencies: ["scan"], status: .running, fraction: 0.7),
            .init(id: "join", title: "Join", dependencies: ["one", "two"])
        ])
        XCTAssertEqual(try graph.layers().map { $0.map(\.id) }, [["scan"], ["one", "two"], ["join"]])
        let visible = graph.displaying(showCompleted: false, paused: true)
        XCTAssertEqual(try visible.layers().map { $0.map(\.id) }, [["one", "two"], ["join"]])
        XCTAssertEqual(visible.nodes.map(\.status), [.paused, .paused, .pending])
        var value = MigrationWorkProgress(stage: "parallel")
        value.workflow = graph
        XCTAssertEqual(try JSONDecoder().decode(MigrationWorkProgress.self, from: JSONEncoder().encode(value)).resolvedWorkflow, graph)
    }
    func testInvalidDependenciesCannotCreateAnInfiniteLayout() {
        for nodes: [MigrationWorkflow.Node] in [
            [.init(id: "a", title: "A", dependencies: ["a"])],
            [.init(id: "a", title: "A", dependencies: ["missing"])],
            [.init(id: "a", title: "A"), .init(id: "a", title: "Duplicate")],
            [.init(id: "a", title: "A", dependencies: ["b"]), .init(id: "b", title: "B", dependencies: ["a"])]
        ] { XCTAssertThrowsError(try MigrationWorkflow(nodes: nodes).layers()) }
        var value = MigrationWorkProgress(stage: "old", stageIndex: 0, stages: ["A"])
        value.workflow = .init(nodes: [.init(id: "bad", title: "Bad", dependencies: ["bad"])])
        XCTAssertEqual(value.resolvedWorkflow?.nodes.first?.id, "stage-0")
    }
    func testFinishedProgressHasNoUnfinishedStagesAndFailedBranchesRemainVisible() throws {
        var value = MigrationWorkProgress(stage: "done", overallFraction: 1, stageIndex: 2, stages: ["A", "B", "C"])
        XCTAssertEqual(value.resolvedWorkflow?.remainingCount, 0)
        XCTAssertEqual(value.resolvedWorkflow?.displaying(showCompleted: false, paused: false).nodes.count, 0)
        value.overallFraction = 0.99; value.waitingForResources = true
        XCTAssertEqual(value.resolvedWorkflow?.nodes.last?.status, .waiting)
        let failed = MigrationWorkflow(nodes: [.init(id: "a", title: "A", status: .failed), .init(id: "b", title: "B", dependencies: ["a"])])
        XCTAssertEqual(failed.displaying(showCompleted: false, paused: false), failed)
    }
    func testApplicationValidationRemainsAUserGateBeforeInternalCleanup() throws {
        let request = MigrationRequest(application: .init(name: "Test", bundleIdentifier: "example", path: ""), sourceParent: .init(path: "/source", bookmark: nil), directoryName: "data", targetRoot: .init(path: "/target", bookmark: nil))
        var record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "a", targetVolumeID: "b", createdAt: Date(), phase: .completed)
        record.awaitingApplicationValidation = true
        var progress: MigrationWorkProgress?
        let reporter = MigrationProgressReporter(record: record, stages: MigrationStages.migrate(archive: false)) { progress = $0.workProgress }
        reporter.begin(record, "verify", index: 12, count: 14, bytes: nil, files: nil)
        reporter.finish(record)
        let graph = try XCTUnwrap(progress?.resolvedWorkflow)
        XCTAssertEqual(graph.nodes.suffix(2).map(\.status), [.confirmation, .pending])
        XCTAssertEqual(graph.nodes.last?.dependencies, ["application-validation"])
        XCTAssertLessThan(progress?.overallFraction ?? 1, 1)
        record.awaitingApplicationValidation = false
        reporter.finish(record)
        XCTAssertEqual(progress?.resolvedWorkflow?.nodes.last?.status, .failed)
        record.originalRemoved = true
        reporter.finish(record)
        XCTAssertEqual(progress?.resolvedWorkflow?.remainingCount, 0)
    }
    func testSnakeLayoutWrapsInBothDirectionsWithoutHorizontalOverflow() throws {
        let graph = MigrationWorkflow.serial((0..<15).map { "Stage \($0)" }, current: 4, finished: false, fraction: 0.3, waiting: false)
        let layout = MigrationWorkflowLayout(layers: try graph.layers(), availableWidth: 650)
        XCTAssertEqual(layout.columns, 3)
        let p = layout.placements
        XCTAssertLessThan(p[0].frame.minX, p[1].frame.minX)
        XCTAssertLessThan(p[1].frame.minX, p[2].frame.minX)
        XCTAssertEqual(p[2].frame.minX, p[3].frame.minX)
        XCTAssertGreaterThan(p[3].frame.minY, p[2].frame.minY)
        XCTAssertGreaterThan(p[3].frame.minX, p[4].frame.minX)
        XCTAssertGreaterThan(p[4].frame.minX, p[5].frame.minX)
        XCTAssertEqual(p[5].frame.minX, p[6].frame.minX)
        for item in p {
            XCTAssertGreaterThanOrEqual(item.frame.minX, 0)
            XCTAssertLessThanOrEqual(item.frame.maxX, 650)
            XCTAssertLessThanOrEqual(item.frame.maxY, layout.size.height)
        }
        XCTAssertGreaterThan(layout.size.height, 290, "Long graphs must overflow vertically into the scroll view")
    }

    func testSnakeLayoutKeepsParallelLayersAndJoinEdgesWhenWrapping() throws {
        let graph = MigrationWorkflow(nodes: [
            .init(id: "a", title: "A"),
            .init(id: "b", title: "B", dependencies: ["a"]),
            .init(id: "c", title: "C", dependencies: ["a"]),
            .init(id: "d", title: "D", dependencies: ["b", "c"]),
            .init(id: "e", title: "E", dependencies: ["a", "d"])
        ])
        let layout = MigrationWorkflowLayout(layers: try graph.layers(), availableWidth: 390)
        let p = Dictionary(uniqueKeysWithValues: layout.placements.map { ($0.node.id, $0) })
        XCTAssertEqual(layout.columns, 2)
        XCTAssertEqual(p["b"]?.frame.minX, p["c"]?.frame.minX)
        XCTAssertFalse(try XCTUnwrap(p["b"]).frame.intersects(try XCTUnwrap(p["c"]).frame))
        for target in layout.placements {
            for id in target.node.dependencies {
                let source = try XCTUnwrap(p[id])
                let points = layout.route(from: source, to: target)
                XCTAssertEqual(points.first?.y, source.frame.midY)
                XCTAssertEqual(points.last?.y, target.frame.midY)
                for point in points {
                    XCTAssertTrue(CGRect(origin: .zero, size: layout.size).contains(point))
                }
                for pair in zip(points, points.dropFirst()) {
                    XCTAssertTrue(pair.0.x == pair.1.x || pair.0.y == pair.1.y, "Edges must stay orthogonal")
                }
            }
        }
    }

    func testSnakeLayoutAdaptsToNarrowAndWideWindowsAndEmptyGraph() throws {
        let graph = MigrationWorkflow.serial(MigrationStages.restore, current: 2, finished: false, fraction: nil, waiting: false)
        for width: CGFloat in [180, 360, 680, 1024] {
            let layout = MigrationWorkflowLayout(layers: try graph.layers(), availableWidth: width)
            XCTAssertEqual(layout.placements.count, MigrationStages.restore.count)
            for pair in layout.placements.enumerated() {
                XCTAssertGreaterThan(pair.element.frame.width, 0)
                XCTAssertLessThanOrEqual(pair.element.frame.maxX, width)
                for other in layout.placements.dropFirst(pair.offset + 1) {
                    XCTAssertFalse(pair.element.frame.intersects(other.frame))
                }
            }
        }
        XCTAssertEqual(MigrationWorkflowLayout(layers: [], availableWidth: 0).size.height, 0)
    }

    /// Render actual shared views, without starting a migration or touching production defaults.
    @MainActor
    func testExecutionModesRenderWithEightItemQueueAndRestore() throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("MacoWorkflowUIValidation", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for restoring in [false, true] {
            for mode in MigrationProgressDisplayMode.allCases {
                let progress = MigrationProgressModel()
                let stages = restoring ? MigrationStages.restore : MigrationStages.migrate(archive: true)
                progress.value = .init(stage: "正在逐文件校验", completedBytes: 6_000_000_000, totalBytes: 15_800_000_000,
                    completedFiles: 870, totalFiles: 915, overallFraction: 0.43, stageIndex: 3, stages: stages)
                let titles = ["Android 开发数据", "Android 用户数据", "Apple 开发数据", "鸿蒙 SDK", "npm 缓存", "用户缓存", "VS Code 数据", "nvm Node 版本"]
                let queue: [MigrationBatchItem] = (0..<8).map { index -> MigrationBatchItem in
                    let state: MigrationBatchItem.State = index < 2 ? .completed : (index == 2 ? .running : .pending)
                    return MigrationBatchItem(id: String(index), title: titles[index],
                        source: "/Users/example/Library/Developer/Long Directory/Project \(index)", state: state)
                }
                let fixture = VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(restoring ? "正在恢复到内置磁盘" : "正在执行迁移").font(.title2.bold())
                        Spacer()
                        Text(mode.title)
                    }
                    if !restoring {
                        MigrationBatchQueueContent(items: queue, phase: .migrating, current: 0.43,
                            paused: false, status: "迁移 3/8：Apple 开发数据", mode: mode)
                    }
                    ScrollView {
                        MigrationProgressTile(state: progress, fallback: nil, showCancel: false,
                            canCancel: false, restoring: restoring, mode: mode) {}
                    }
                    Divider()
                    HStack { Text(restoring ? "暂停恢复" : "暂停迁移"); Spacer(); Text(restoring ? "取消恢复" : "取消迁移") }
                }.padding(20).frame(width: 760, height: 700)
                    .background(Color.white).environment(\.colorScheme, .light)
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                let host = NSHostingView(rootView: fixture)
                host.frame = CGRect(x: 0, y: 0, width: 760, height: 700)
                let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: .aqua)
                window.contentView = host
                window.layoutIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                let path = output.appendingPathComponent("\(restoring ? "restore" : "migration")-\(mode.rawValue).png")
                try data.write(to: path)
                XCTAssertGreaterThan(data.count, 10_000)
                print("Workflow UI render: " + path.path)
            }
        }
    }

}

extension MigrationWorkflowTests {
    func testBothDisplayModesKeepCompletedNodesAndTheirDependencies() throws {
        for stages in [MigrationStages.restore, MigrationStages.migrate(archive: true)] {
            let graph = MigrationWorkflow.serial(stages, current: 3, finished: false, fraction: 0.4, waiting: false)
            for mode in MigrationProgressDisplayMode.allCases {
                let view = MigrationWorkflowView(workflow: graph, paused: true, mode: mode)
                XCTAssertEqual(view.visible.nodes.count, stages.count)
                XCTAssertEqual(view.visible.nodes.prefix(3).map(\.status), [.completed, .completed, .completed])
                XCTAssertEqual(view.visible.nodes[3].status, .paused)
                XCTAssertEqual(view.visible.nodes[3].dependencies, ["stage-2"])
                let complete = MigrationWorkflow.serial(stages, current: stages.count - 1, finished: true, fraction: 1, waiting: false)
                XCTAssertEqual(MigrationWorkflowView(workflow: complete, mode: mode).visible.nodes.count, stages.count)
            }
        }
    }

    @MainActor
    func testCanvasHasNativeZoomPanningAndDoesNotResetViewportForByteProgress() throws {
        let graph = MigrationWorkflow.serial(MigrationStages.migrate(archive: true), current: 2, finished: false, fraction: 0.4, waiting: false)
        let root = NSHostingView(rootView: MigrationWorkflowView(workflow: graph))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 380), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = root
        root.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> WorkflowScrollView? {
            if let scroll = view as? WorkflowScrollView { return scroll }
            return view.subviews.lazy.compactMap { find($0) }.first
        }
        let scroll = try XCTUnwrap(find(root))
        XCTAssertTrue(scroll.hasHorizontalScroller && scroll.hasVerticalScroller && scroll.allowsMagnification)
        XCTAssertEqual(scroll.minMagnification, 0.5)
        XCTAssertEqual(scroll.maxMagnification, 2.5)
        scroll.setMagnification(1.5, centeredAt: .zero)
        scroll.zoomChanged?(1.5)
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(scroll.magnification, 1.5, accuracy: 0.001)
        scroll.contentView.scroll(to: .zero)
        let pan = try XCTUnwrap(scroll.gestureRecognizers.compactMap { $0 as? NSPanGestureRecognizer }.first { $0.target is MigrationWorkflowCanvas.Coordinator })
        let coordinator = try XCTUnwrap(pan.target as? MigrationWorkflowCanvas.Coordinator)
        pan.setTranslation(CGPoint(x: 0, y: -80), in: scroll.contentView)
        coordinator.pan(pan)
        XCTAssertGreaterThan(scroll.contentView.bounds.origin.y, 0)
        let origin = scroll.contentView.bounds.origin
        var nodes = graph.nodes
        nodes[2].fraction = 0.7
        let updated = MigrationWorkflow(nodes: nodes)
        root.rootView = MigrationWorkflowView(workflow: updated)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(scroll.contentView.bounds.origin, origin)
    }
}


extension MigrationWorkflowTests {
    func testResultGraphStopsActiveNodesAndKeepsCompletedHistory() {
        let graph = MigrationWorkflow.serial(["Scan", "Copy", "Verify"], current: 1, finished: false, fraction: 0.4, waiting: false)
        let stopped = graph.stoppingActiveNodes()
        XCTAssertEqual(stopped.nodes.map(\.status), [.completed, .failed, .pending])
        XCTAssertEqual(stopped.nodes.map(\.dependencies), graph.nodes.map(\.dependencies))
    }
}

extension MigrationWorkflowTests {
    func testProgressPresentationRejectsInvalidValuesAndNeverRoundsUpToPrematureCompletion() {
        for value in [Double.nan, .infinity, -.infinity] {
            XCTAssertNil(TaskProgressPresentation(fraction: value, status: .active).fraction)
        }
        XCTAssertEqual(TaskProgressPresentation(fraction: -2, status: .active).fraction, 0)
        XCTAssertEqual(TaskProgressPresentation(fraction: 2, status: .active).fraction, 1)
        XCTAssertEqual(TaskProgressPresentation(fraction: 0.99999, status: .active).percentage, "99%")
        XCTAssertEqual(TaskProgressPresentation(fraction: nil, status: .completed).percentage, "100%")
        XCTAssertNil(TaskProgressPresentation(fraction: nil, status: .paused).percentage)
    }
    func testProgressMotionStopsForPauseWaitingErrorsReduceMotionAndBackground() {
        let active = TaskProgressPresentation(fraction: 0.4, status: .active)
        XCTAssertTrue(active.animates(reduceMotion: false, sceneActive: true))
        XCTAssertFalse(active.animates(reduceMotion: true, sceneActive: true))
        XCTAssertFalse(active.animates(reduceMotion: false, sceneActive: false))
        for status: TaskProgressStatus in [.paused, .waiting, .confirmation, .completed, .failed, .idle] {
            XCTAssertFalse(TaskProgressPresentation(fraction: 0.4, status: status).animates(reduceMotion: false, sceneActive: true))
        }
        XCTAssertFalse(TaskProgressPresentation(fraction: 1, status: .active).animates(reduceMotion: false, sceneActive: true))
        XCTAssertTrue(TaskProgressPresentation(fraction: nil, status: .active).animates(reduceMotion: false, sceneActive: true))
    }
    func testProgressSmoothingOnlyFollowsRealForwardUpdatesWithinTheSameOperation() {
        XCTAssertTrue(TaskProgressPresentation.smooths(from: 0.2, to: 0.5, sameOperation: true))
        XCTAssertFalse(TaskProgressPresentation.smooths(from: 0.5, to: 0.2, sameOperation: true))
        XCTAssertFalse(TaskProgressPresentation.smooths(from: 0.2, to: 0.5, sameOperation: false))
        XCTAssertFalse(TaskProgressPresentation.smooths(from: nil, to: 0.5, sameOperation: true))
        XCTAssertFalse(TaskProgressPresentation.smooths(from: 0.5, to: nil, sameOperation: true))
    }
    @MainActor
    func testProgressComponentRendersKnownUnknownAndStoppedStatesInActiveAndInactiveScenes() throws {
        let root = VStack(alignment: .leading, spacing: 22) {
            Text("任务进度组件").font(.title2.bold())
            TaskProgressBar(title: "本阶段 · 复制文件", fraction: 0.43)
            TaskProgressBar(title: "扫描目录", fraction: nil, detail: "已发现 12,840 个文件，正在继续统计")
            TaskProgressBar(title: "已暂停", fraction: 0.43, status: .paused)
            TaskProgressBar(title: "等待资源", fraction: 0.43, status: .waiting)
            TaskProgressBar(title: "操作完成", fraction: 1, status: .completed)
            TaskProgressBar(title: "校验未通过", fraction: 0.73, status: .failed)
        }.padding(24).frame(width: 620).background(Color(nsColor: .windowBackgroundColor))
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("MacoWorkflowUIValidation")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for active in [false, true] {
            let view = NSHostingView(rootView: root.environment(\.scenePhase, active ? .active : .background))
            view.frame = NSRect(origin: .zero, size: view.fittingSize)
            view.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let path = output.appendingPathComponent(active ? "progress-components.png" : "progress-static.png")
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: path)
            XCTAssertGreaterThan(view.frame.height, 250)
            print("Progress UI render: " + path.path)
        }
    }
}

@MainActor
private final class ProgressRenderFixture: ObservableObject {
    @Published var fraction = 0.2
}
private struct ProgressRenderFixtureView: View {
    @ObservedObject var model: ProgressRenderFixture
    var body: some View {
        TaskProgressBar(title: "Copy", fraction: model.fraction)
            .accentColor(.blue).padding(12).frame(width: 500, height: 65)
            .environment(\.scenePhase, .background)
    }
}
extension MigrationWorkflowTests {
    @MainActor
    func testProgressFillTracksChangedNativeValueWithoutRemountingTheView() throws {
        let model = ProgressRenderFixture()
        let host = NSHostingView(rootView: ProgressRenderFixtureView(model: model))
        host.frame = NSRect(x: 0, y: 0, width: 500, height: 65)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        func filledPixels() throws -> Int {
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            var count = 0
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                    if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                       color.blueComponent > 0.7, color.redComponent < 0.3, color.greenComponent < 0.65 { count += 1 }
                }
            }
            return count
        }
        let initial = try filledPixels()
        XCTAssertGreaterThan(initial, 100)
        model.fraction = 0.6
        let advanced = try filledPixels()
        XCTAssertGreaterThan(advanced, initial * 2, "The fill must follow the new value, not just its text label")
        model.fraction = 0.1
        XCTAssertLessThan(try filledPixels(), initial, "A new lower value must reset the fill too")
    }
}

extension MigrationWorkflowTests {
    func testTransferDetailRetainsCompletedStagesAndSurvivesCheckpointEncoding() throws {
        let request = MigrationRequest(application: .init(name: "Test", bundleIdentifier: "test", path: ""), sourceParent: .init(path: "/source", bookmark: nil), directoryName: "data", targetRoot: .init(path: "/target", bookmark: nil))
        var record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .copying)
        let reporter = MigrationProgressReporter(record: record, stages: ["scan", "pack", "extract"]) { _ in }
        reporter.begin(record, "pack", index: 1, count: 3, bytes: nil, files: nil)
        let part = MigrationTransferActivity(operation: .creatingArchive, name: "transfer.7z.003", partIndex: 3, generatedParts: 3, bytes: 100, totalBytes: 512)
        reporter.activity(part)
        reporter.begin(record, "extract", index: 2, count: 3, bytes: nil, files: nil)
        reporter.activity(.init(operation: .readingArchive, name: "transfer.7z.002", partIndex: 2, partCount: 3, bytes: 20, totalBytes: 512))
        record.phase = .completed; record.originalRemoved = true
        let finished = reporter.finish(record)
        let decoded = try JSONDecoder().decode(MigrationRecord.self, from: JSONEncoder().encode(finished))
        let nodes = try XCTUnwrap(decoded.workProgress?.resolvedWorkflow?.nodes)
        XCTAssertEqual(nodes[1].status, .completed)
        XCTAssertEqual(nodes[1].activity, part)
        XCTAssertEqual(nodes[2].activity?.name, "transfer.7z.002")
        XCTAssertEqual(MigrationWorkflowView(workflow: .init(nodes: nodes), mode: .overview).visible.nodes.count, 3)
        let layout = MigrationWorkflowLayout(layers: try MigrationWorkflow(nodes: nodes).layers(), availableWidth: 600)
        XCTAssertGreaterThan(layout.cardHeight, 72)
        XCTAssertTrue(layout.placements.allSatisfy { $0.frame.height == layout.cardHeight })
    }
    func testLegacyWorkerAndWorkflowSnapshotsDoNotRequireTransferDetails() throws {
        let worker = try JSONDecoder().decode(MigrationBackgroundJobStatus.self, from: Data(#"{"done":false,"bytes":0,"files":0,"result":0}"#.utf8))
        XCTAssertNil(worker.transferActivity)
        let progress = try JSONDecoder().decode(MigrationWorkProgress.self, from: Data(#"{"stage":"copy","completedBytes":0,"completedFiles":0,"waitingForResources":false}"#.utf8))
        XCTAssertNil(progress.stageActivities)
        let node = try JSONDecoder().decode(MigrationWorkflow.Node.self, from: Data(#"{"id":"a","title":"copy","dependencies":[],"status":"running"}"#.utf8))
        XCTAssertNil(node.activity)
    }
    @MainActor
    func testArchivePartAndCurrentMigrationFileRenderInBothDisplayModes() throws {
        let graph = MigrationWorkflow(nodes: [
            .init(id: "pack", title: "创建 7z 分包", status: .completed,
                activity: .init(operation: .creatingArchive, name: "transfer.7z.012", partIndex: 12, partCount: 12, generatedParts: 12, finished: true)),
            .init(id: "extract", title: "解包迁移数据", dependencies: ["pack"], status: .running,
                activity: .init(operation: .readingArchive, name: "transfer.7z.003", partIndex: 3, partCount: 12, bytes: 125_000_000, totalBytes: 536_870_912)),
            .init(id: "copy", title: "创建运行副本", dependencies: ["extract"],
                activity: .init(operation: .transferringFile, name: "nested/long-development-file.txt"))
        ])
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("MacoWorkflowUIValidation")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for mode in MigrationProgressDisplayMode.allCases {
            let view = NSHostingView(rootView: MigrationWorkflowView(workflow: graph, mode: mode).padding(20).frame(width: 760, height: 440).background(Color.white).environment(\.colorScheme, .light))
            view.frame = NSRect(x: 0, y: 0, width: 760, height: 440)
            let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            window.layoutIfNeeded()
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let path = output.appendingPathComponent("archive-parts-" + mode.rawValue + ".png")
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: path)
            print("Archive part UI render: " + path.path)
        }
    }
}


extension MigrationWorkflowTests {
    func testChangingWorkflowDoesNotAttachOldArchiveDetailToCleanupStage() {
        let request = MigrationRequest(application: .init(name: "Test", bundleIdentifier: "test", path: ""), sourceParent: .init(path: "/source", bookmark: nil), directoryName: "data", targetRoot: .init(path: "/target", bookmark: nil))
        var record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .completed)
        record.originalRemoved = true
        record.workProgress = .init(stage: "pack", stageIndex: 1, stages: ["scan", "pack"],
            stageActivities: ["stage-1": .init(operation: .creatingArchive, name: "transfer.7z.003")])
        let reporter = MigrationProgressReporter(record: record, stages: ["check", "clean"]) { _ in }
        var saved: MigrationRecord?
        reporter.checkpoint = { saved = $0 }
        reporter.begin(record, "clean", index: 1, count: 2, bytes: nil, files: nil)
        let result = reporter.finish(record)
        XCTAssertNil(result.workProgress?.stageActivities)
        XCTAssertEqual(saved?.workProgress?.overallFraction, 1)
        XCTAssertTrue(result.workProgress?.resolvedWorkflow?.nodes.allSatisfy { $0.activity == nil } == true)
    }
}


extension MigrationWorkflowTests {
    func testRollbackSnapshotKeepsCompletedPartAndLastFailedRead() throws {
        let request = MigrationRequest(application: .init(name: "Test", bundleIdentifier: "test", path: ""), sourceParent: .init(path: "/source", bookmark: nil), directoryName: "data", targetRoot: .init(path: "/target", bookmark: nil))
        var record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "internal", targetVolumeID: "external", createdAt: Date(), phase: .rolledBack)
        let reporter = MigrationProgressReporter(record: record, stages: ["pack", "read", "verify"]) { _ in }
        reporter.begin(record, "pack", index: 0, count: 3, bytes: nil, files: nil)
        reporter.activity(.init(operation: .creatingArchive, name: "transfer.7z.003", partCount: 3, finished: true))
        reporter.begin(record, "read", index: 1, count: 3, bytes: 100, files: nil)
        reporter.activity(.init(operation: .readingArchive, name: "transfer.7z.002", partIndex: 2, partCount: 3))
        reporter.update(bytes: 40, files: 0)
        record = reporter.stopped(record)
        let decoded = try JSONDecoder().decode(MigrationRecord.self, from: JSONEncoder().encode(record))
        let nodes = try XCTUnwrap(decoded.workProgress?.resolvedWorkflow?.nodes)
        XCTAssertEqual(nodes.map(\.status), [.completed, .failed, .pending])
        XCTAssertEqual(nodes[0].activity?.partCount, 3)
        XCTAssertEqual(nodes[1].activity?.name, "transfer.7z.002")
        XCTAssertEqual(decoded.workProgress?.completedBytes, 40)
        XCTAssertLessThan(decoded.workProgress?.overallFraction ?? 1, 1)
    }
}

extension MigrationWorkflowTests {
    @MainActor
    func testUnknownProgressIsAnchoredAtLeadingEdgeWhenInactive() throws {
        let view = NSHostingView(rootView: TaskProgressBar(title: "Unknown", fraction: nil)
            .accentColor(.blue).padding(12).frame(width: 500, height: 65).environment(\.scenePhase, .background))
        view.frame = NSRect(x: 0, y: 0, width: 500, height: 65)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        var leadingBlue = 0, restBlue = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                if let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                   c.blueComponent > c.redComponent + 0.1, c.blueComponent > 0.5 {
                    if x < bitmap.pixelsWide / 10 { leadingBlue += 1 } else { restBlue += 1 }
                }
            }
        }
        XCTAssertGreaterThan(leadingBlue, 0)
        XCTAssertEqual(restBlue, 0, "Unknown progress must not leave a frozen segment in the middle")
    }
}

extension MigrationWorkflowTests {
    private func backgroundFixture(phase: MigrationRecord.Phase = .backingUp) -> MigrationRecord {
        let request = MigrationRequest(application: .init(name: "Apple Developer", bundleIdentifier: "fixture", path: ""),
            sourceParent: .init(path: "/fixture", bookmark: nil), directoryName: "Developer",
            targetRoot: .init(path: "/fixture-external", bookmark: nil), transferMethod: .direct)
        var record = MigrationRecord(id: UUID(), request: request, sourceVolumeID: "source", targetVolumeID: "target", createdAt: Date(timeIntervalSince1970: 100), phase: phase)
        record.sourceBytes = 100
        record.workProgress = .init(stage: "复制迁移前备份", totalBytes: 100, totalFiles: 100, overallFraction: 0,
            stageIndex: 1, stages: ["校验原始数据", "复制迁移前备份", "校验备份"])
        return record
    }
    private func backgroundEntry(_ record: MigrationRecord, bytes: Int = 30, index: Int = 1, date: Date = Date(timeIntervalSince1970: 200)) throws -> OperationLogEntry {
        let raw: [String: Any] = ["id": record.id.uuidString, "event": "progress", "index": index, "stage": "复制迁移前备份", "bytes": bytes, "files": 30, "overall": 0.1, "waiting": false, "pid": 42,
            "timestamp": ISO8601DateFormatter().string(from: date)]
        let text = String(decoding: try JSONSerialization.data(withJSONObject: raw), as: UTF8.self)
        return .init(id: "entry", timestamp: date, event: "progress", level: .info, summary: "", raw: text, source: "migration.log", pid: 42)
    }
    func testBackgroundViewerOverlaysRealCountersWithoutChangingJournalRecord() throws {
        let record = backgroundFixture()
        let row = BackgroundMigrationTask(record: record, entries: [try backgroundEntry(record)], now: Date(timeIntervalSince1970: 205), processAlive: { $0 == 42 })
        XCTAssertTrue(row.live)
        XCTAssertEqual(row.progress?.completedBytes, 30)
        XCTAssertEqual(row.progress?.stageFraction, 0.3)
        XCTAssertEqual(row.progress?.overallFraction, 0.1)
        XCTAssertEqual(record.workProgress?.completedBytes, 0)
        XCTAssertFalse(row.unavailable().live)
    }
    func testBackgroundViewerDoesNotReportStaleOrDeadProcessAsRunning() throws {
        let record = backgroundFixture(), entries = [try backgroundEntry(backgroundFixture())]
        XCTAssertFalse(BackgroundMigrationTask(record: record, entries: entries, now: Date(timeIntervalSince1970: 205), processAlive: { _ in true }).live)
        let progress = [try backgroundEntry(record)]
        XCTAssertFalse(BackgroundMigrationTask(record: record, entries: progress, now: Date(timeIntervalSince1970: 250), processAlive: { _ in true }).live)
        XCTAssertFalse(BackgroundMigrationTask(record: record, entries: progress, now: Date(timeIntervalSince1970: 205), processAlive: { _ in false }).live)
    }
    func testBackgroundViewerKeepsTerminalFailureAndNeverReusesPreviousStageTotals() throws {
        var failed = backgroundFixture(phase: .rolledBack)
        failed.message = "memory limit"; failed.workProgress?.completedBytes = 10
        let row = BackgroundMigrationTask(record: failed, entries: [try backgroundEntry(failed, bytes: 99)], now: Date(timeIntervalSince1970: 205), processAlive: { _ in true })
        XCTAssertFalse(row.live); XCTAssertEqual(row.status, .failed)
        XCTAssertEqual(row.progress?.completedBytes, 10); XCTAssertEqual(row.record.message, "memory limit")
        let record = backgroundFixture()
        let changed = BackgroundMigrationTask(record: record, entries: [try backgroundEntry(record, index: 2)], now: Date(timeIntervalSince1970: 205), processAlive: { _ in true })
        XCTAssertNil(changed.progress?.totalBytes); XCTAssertNil(changed.progress?.stageFraction)
    }
    @MainActor
    func testBackgroundViewerReadsFixturesWithoutWritingAndRenders() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Maco-viewer-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = MigrationJournal(directory: root.appendingPathComponent("journal"))
        var record = backgroundFixture(phase: .rolledBack)
        record.message = "迁移内存达到安全上限，已停止并保留有效数据。"
        try journal.save(record)
        let log = root.appendingPathComponent("migration.log")
        try (try backgroundEntry(record, date: Date()).raw + "\n").write(to: log, atomically: true, encoding: .utf8)
        let before = try Data(contentsOf: root.appendingPathComponent("journal/" + record.id.uuidString + ".json"))
        let model = BackgroundMigrationTasksViewModel(reader: .init(journal: journal, logURL: log))
        await model.refresh()
        XCTAssertEqual(model.tasks.count, 1)
        XCTAssertEqual(model.selected?.record.message, record.message)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("journal/" + record.id.uuidString + ".json")), before)
        let host = NSHostingView(rootView: BackgroundMigrationTasksView(model: model).frame(width: 1050, height: 850).environment(\.colorScheme, .light))
        host.frame = NSRect(x: 0, y: 0, width: 1050, height: 850)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 10_000)
        try png.write(to: URL(fileURLWithPath: "/Volumes/WD_BLACK/.maco-codex-validation/2026-12-05/background-migration-view.png"))
        window.contentView = nil
    }
}
