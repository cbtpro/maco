import Combine
import Foundation
import ServiceManagement

@MainActor
final class AutomationViewModel: ObservableObject {
    @Published private(set) var state = BackgroundScheduleState()
    @Published private(set) var serviceStatus: SMAppService.Status = .notRegistered
    @Published private(set) var busy = false
    @Published var error: String?
    private var serviceGeneration = 0
    private var refreshing = false
    private var service: SMAppService { .agent(plistName: "com.chenbitao.maco.background-agent.plist") }
    var canEdit: Bool { serviceStatus == .enabled && !busy }
    func refresh() async {
        #if MACO_TEST_HOST
        return
        #else
        let generation = serviceGeneration
        serviceStatus = service.status
        guard serviceStatus == .enabled else { error = nil; return }
        guard !refreshing else { return }
        refreshing = true; defer { refreshing = false }
        do {
            let response: (Data?, String?) = try await BackgroundServiceClient.agent { proxy, finish in proxy.scheduleState { finish(($0, $1)) } }
            let value = try BackgroundServiceClient.decode(response, as: BackgroundScheduleState.self)
            try value.validate()
            guard generation == serviceGeneration, service.status == .enabled else { return }
            state = value; error = nil
        } catch {
            guard generation == serviceGeneration, service.status == .enabled else { return }
            self.error = error.localizedDescription
        }
        #endif
    }
    func setServiceEnabled(_ enabled: Bool) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        serviceGeneration += 1; error = nil
        #if MACO_TEST_HOST
        error = "测试宿主不能控制真实应用。"
        #else
        do {
            if enabled { try service.register() } else { try await service.unregister() }
            MigrationLog.shared.write(enabled ? "background.agent_registered" : "background.agent_unregistered")
            serviceStatus = service.status
            await refresh()
        } catch {
            serviceStatus = service.status
            if !enabled && (serviceStatus == .notRegistered || serviceStatus == .notFound) {
                self.error = nil
                MigrationLog.shared.write("background.agent_unregistered", fields: ["statusVerified": true])
            } else { self.error = error.localizedDescription }
        }
        #endif
    }
    func save(_ jobs: [ScheduledBackgroundTask]) async {
        guard canEdit else { return }
        busy = true; defer { busy = false }
        do {
            var checked = state; try checked.replaceJobs(jobs, now: Date())
            let data = try JSONEncoder().encode(jobs)
            let error: String? = try await BackgroundServiceClient.agent { proxy, finish in proxy.replaceSchedules(data, reply: finish) }
            if let error { throw BackgroundServiceError(message: error) }
            MigrationLog.shared.write("background.schedules_saved", fields: ["count": jobs.count])
            await refresh()
        } catch { self.error = error.localizedDescription }
    }
    func run(_ job: ScheduledBackgroundTask) async {
        guard canEdit else { return }
        do {
            let error: String? = try await BackgroundServiceClient.agent { proxy, finish in proxy.runScheduledTask(job.id.uuidString, reply: finish) }
            if let error { throw BackgroundServiceError(message: error) }
            MigrationLog.shared.write("background.task_requested", fields: ["taskID": job.id.uuidString, "kind": job.kind.rawValue])
            await refresh()
        } catch { self.error = error.localizedDescription }
    }
    func observe() async {
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
        }
    }
}
