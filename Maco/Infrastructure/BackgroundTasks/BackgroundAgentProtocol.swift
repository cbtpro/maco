import Foundation

@objc protocol BackgroundAgentXPC {
    func systemSnapshot(reply: @escaping (Data?, String?) -> Void)
    func scheduleState(reply: @escaping (Data?, String?) -> Void)
    func replaceSchedules(_ data: Data, reply: @escaping (String?) -> Void)
    func runScheduledTask(_ id: String, reply: @escaping (String?) -> Void)
    func webServiceStatus(reply: @escaping (Data?, String?) -> Void)
    func configureWebService(_ enabled: Bool, allowLAN: Bool, reply: @escaping (String?) -> Void)
    func openWebManagement(reply: @escaping (Data?, String?) -> Void)
    func registerWebFileOperations(_ endpoint: NSXPCListenerEndpoint, reply: @escaping () -> Void)
}

@objc protocol WebNativeOperationsXPC {
    func performWebFileOperation(_ data: Data, reply: @escaping (Data?, String?) -> Void)
}
