import Combine
import Foundation
import SwiftUI

/// A read-only preview, independent of the migration approval and application-quit paths.
@MainActor
final class MigrationProcessInspectionModel: ObservableObject {
    typealias Reader = (MigrationRequest) async throws -> MigrationProcessCheckReport
    @Published private(set) var checking = false
    @Published private(set) var stoppingDeveloperTasks = false
    @Published private(set) var source: String?
    @Published private(set) var report: MigrationProcessCheckReport?
    @Published private(set) var error: String?
    @Published private(set) var timestamp: Date?
    private let reader: Reader
    init(reader: Reader? = nil) {
        self.reader = reader ?? { try await MigrationApplicationController().inspectProcesses($0) }
    }
    func check(_ request: MigrationRequest, stoppingDeveloperTasks: Bool = false) {
        guard !checking else { return }
        checking = true; self.stoppingDeveloperTasks = stoppingDeveloperTasks; source = request.source.path; report = nil; error = nil; timestamp = nil
        Task {
            defer { checking = false; self.stoppingDeveloperTasks = false }
            do {
                if stoppingDeveloperTasks { try await MigrationApplicationController().stopDeveloperTasks(request) }
                report = try await reader(request); timestamp = Date()
            }
            catch { self.error = error.localizedDescription }
        }
    }
    func reset() {
        guard !checking else { return }
        source = nil; report = nil; error = nil; timestamp = nil
    }
}

struct MigrationProcessInspectionView: View {
    @ObservedObject var model: MigrationProcessInspectionModel
    var body: some View {
        DebugComponentBoundary("MigrationProcessInspectionView") {
            GroupBox(L10n.tr("进程占用检查（只读）")) {
                VStack(alignment: .leading, spacing: 8) {
                    if model.checking { HStack { ProgressView().controlSize(.small); Text(model.stoppingDeveloperTasks ? L10n.tr("正在正常停止开发任务，随后重新检查占用；不会移动数据。") : L10n.tr("正在检查进程信息，不会退出应用或移动数据。")) } }
                    if let source = model.source { Text(source).foregroundStyle(.secondary).textSelection(.enabled) }
                    if let report = model.report {
                        Text(L10n.format("已尝试检查 %@ 个进程", String(report.checkedProcesses)))
                        if report.canProceed {
                            Label(L10n.tr("本次检查未发现目录占用。"), systemImage: "checkmark.circle").foregroundStyle(.green)
                        }
                        if !report.failureMessage.isEmpty { Text(report.failureMessage).textSelection(.enabled) }
                    }
                    if let error = model.error { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
                    if let timestamp = model.timestamp { Text(L10n.format("检查时间：%@", L10n.date(timestamp))).foregroundStyle(.secondary) }
                    Text(L10n.tr(DistributionCapabilities.controlsOtherApplications ? "这是当前进程状态的快照，不代表迁移已获准。开始前仍会请求相关应用正常退出并重新检查，失败时不会移动原件。" : DistributionCapabilities.manualProcessPreparation))
                        .foregroundStyle(.secondary)
                }.font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }
        }
    }
}
