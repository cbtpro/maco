import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    #if DEBUG && !MACO_TEST_HOST
    /// A local maintenance entry point; all data operations remain in the normal engine.
    /// Only an existing journal UUID is accepted, never paths or arbitrary commands.
    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        guard args.count == 4, args[1] == "--migration-maintenance" else { return }
        let operation = args[2]
        guard ["retry", "retry-direct", "clean", "clean-all"].contains(operation), let id = UUID(uuidString: args[3]) else { return }
        Task {
            do {
                let journal = MigrationJournal()
                var selected = try journal.records().first(where: { $0.id == id })
                if selected == nil, operation == "retry-direct" { selected = try journal.archivedFailure(id) }
                guard let record = selected, record.phase == .rolledBack,
                      !record.originalRemoved else { throw MigrationFailure("维护操作只接受已安全回滚的既有任务。") }
                let engine = MigrationEngine(journal: journal, applications: MigrationApplicationController())
                MigrationLog.shared.write("maintenance.started", fields: ["operation": operation, "id": id.uuidString, "source": record.source.path])
                if operation == "clean-all" {
                    var cleaned = 0, skipped = 0
                    for failure in try await engine.history() where failure.phase == .rolledBack {
                        do {
                            if try await engine.cleanFailedResidue(failure) { cleaned += 1 } else { skipped += 1 }
                        } catch {
                            skipped += 1
                            MigrationLog.shared.write("maintenance.cleanup_failed", fields: ["id": failure.id.uuidString, "message": error.localizedDescription])
                        }
                    }
                    let current = try await engine.history()
                    let target = current.first { $0.phase == .completed && $0.targetVolumeID == record.targetVolumeID && $0.request.targetRoot.path == record.request.targetRoot.path }?.request.targetRoot ?? record.request.targetRoot
                    let empty = try await engine.recycleEmptyUntrackedTransactions(target)
                    MigrationLog.shared.write("maintenance.finished", fields: ["operation": operation, "success": true, "cleaned": cleaned, "skipped": skipped, "empty": empty])
                } else if operation == "clean" {
                    let cleaned = try await engine.cleanFailedResidue(record)
                    MigrationLog.shared.write("maintenance.finished", fields: ["operation": operation, "id": id.uuidString, "success": cleaned])
                } else {
                    // Retry the selected source through its saved authorization and full preflight.
                    // Never reuse the failed plan or suppress occupancy/permission checks.
                    let request: MigrationRequest
                    if operation == "retry-direct" {
                        request = MigrationRequest(application: record.request.application, sourceParent: record.request.sourceParent,
                            directoryName: record.request.directoryName, targetRoot: record.request.targetRoot,
                            profile: record.request.profile, transferMethod: .direct)
                    } else { request = record.request }
                    MigrationLog.shared.write("maintenance.transfer_method", fields: ["method": request.transferMethod.rawValue, "source": request.source.path])
                    let plan = try await engine.prepare(request)
                    let result = try await engine.migrate(plan)
                    MigrationLog.shared.write("maintenance.finished", fields: ["operation": operation, "id": result.id.uuidString,
                        "phase": result.phase.rawValue, "originalRemoved": result.originalRemoved, "success": result.phase == .completed])
                }
            } catch {
                MigrationLog.shared.write("maintenance.failed", fields: ["operation": operation, "id": id.uuidString, "message": error.localizedDescription])
            }
        }
    }
    #endif

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        #if !MACO_TEST_HOST
        if MigrationTaskWindowController.shared.hasSession {
            MigrationTaskWindowController.shared.showCurrent()
            return false
        }
        #endif
        return true
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        #if !MACO_TEST_HOST
        let tasks = MigrationTaskWindowController.shared
        guard tasks.hasSession else { return nil }
        let menu = NSMenu()
        let item = NSMenuItem(title: L10n.tr("显示任务窗口"), action: #selector(MigrationTaskWindowController.showCurrent), keyEquivalent: "")
        item.target = tasks; menu.addItem(item)
        return menu
        #else
        return nil
        #endif
    }

}
