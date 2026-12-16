import Foundation

/// The login agent's helper exposes only querying. Credential changes are restricted to the main app.
@objc protocol MacoAIUsageReadingXPC: MacoDirectoryGrantXPC {
    func refreshAIUsage(_ kind: String, reply: @escaping (Data?, String?) -> Void)
    func aiUsageCredentialStatus(reply: @escaping (Data?, String?) -> Void)
}
@objc protocol MacoAIUsageXPC: MacoAIUsageReadingXPC {
    func browserStorageProfiles(reply: @escaping (Data?, String?) -> Void)
    func importOpenAIBrowserStorage(_ profileID: String, reply: @escaping (Data?, String?) -> Void)
    func connectOpenAISession(_ data: Data, reply: @escaping (Data?, String?) -> Void)
    func configureAIUsage(_ data: Data, reply: @escaping (String?) -> Void)
    func disconnectAIUsage(_ kind: String, reply: @escaping (String?) -> Void)
}
