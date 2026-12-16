import Foundation

/// Compile-time distribution policy; HTTP callers and preferences cannot enable restricted features.
enum DistributionCapabilities {
    static let containersAvailable = true
    static var controlsOtherApplications: Bool {
        #if MACO_APP_STORE
        return false
        #else
        return true
        #endif
    }
    static let manualProcessPreparation = "App Store 版不会关闭其他应用或终止其后台进程。请先保存工作，手动退出相关应用并停止下载、构建及调试任务；Maco 仍会检查实际占用，有冲突时停止操作并显示原因。"
}
