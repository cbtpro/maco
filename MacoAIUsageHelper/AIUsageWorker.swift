import Foundation

final class AIUsageWorker: NSObject, MacoAIUsageXPC {
    private var directoryGrantLease: SandboxDirectoryLease?
    func authorizeDirectories(_ data: Data, reply: @escaping (String?) -> Void) {
        do { directoryGrantLease = try SandboxDirectoryGrants.install(data); reply(nil) } catch { reply(error.localizedDescription) }
    }
    private func engine() throws -> AIUsageEngine {
        guard let parent = Bundle.main.object(forInfoDictionaryKey: "MacoParentBundleIdentifier") as? String,
              let directory = AIUsageCache.sharedDirectory else { throw AIUsageError.cacheWrite }
        return AIUsageEngine(cache: .init(directory: directory), credentials: WorkerAIUsageCredentials(parentIdentifier: parent))
    }
    func refreshAIUsage(_ raw: String, reply: @escaping (Data?, String?) -> Void) {
        Task.detached(priority: .utility) {
            do {
                let directoryLease = try SandboxDirectoryGrants.acquire()
                defer { withExtendedLifetime(directoryLease) {} }
                guard let kind = AIUsageKind(rawValue: raw) else { throw AIUsageError.invalidData }
                let value = try await self.engine().refresh(kind)
                reply(try JSONEncoder().encode(value), nil)
            } catch { reply(nil, (error as? AIUsageError ?? .network).rawValue) }
        }
    }
    func aiUsageCredentialStatus(reply: @escaping (Data?, String?) -> Void) {
        do { reply(try JSONEncoder().encode(engine().status()), nil) }
        catch { reply(nil, (error as? AIUsageError ?? .keychain).rawValue) }
    }
    func browserStorageProfiles(reply: @escaping (Data?, String?) -> Void) {
        Task.detached(priority: .utility) {
            do {
                let directoryLease = try SandboxDirectoryGrants.acquire()
                defer { withExtendedLifetime(directoryLease) {} }
                reply(try JSONEncoder().encode(BrowserProfileDiscovery.profiles()), nil)
            }
            catch { reply(nil, BrowserStorageError.unavailable.rawValue) }
        }
    }
    func importOpenAIBrowserStorage(_ profileID: String, reply: @escaping (Data?, String?) -> Void) {
        Task.detached(priority: .utility) {
            do {
                let directoryLease = try SandboxDirectoryGrants.acquire()
                defer { withExtendedLifetime(directoryLease) {} }
                guard profileID.utf8.count <= 128 else { throw BrowserStorageError.unavailable }
                let source = try BrowserProfileDiscovery.source(profileID)
                guard let tool = Bundle.main.url(forResource: "BrowserStorageReader", withExtension: nil) else { throw BrowserStorageError.readerMissing }
                let payload = try ChromiumStorageReader(executable: tool).read(source: source)
                reply(try JSONEncoder().encode(payload), nil)
            } catch { reply(nil, (error as? BrowserStorageError ?? .invalidData).rawValue) }
        }
    }
    func connectOpenAISession(_ data: Data, reply: @escaping (Data?, String?) -> Void) {
        Task.detached(priority: .utility) {
            do {
                let directoryLease = try SandboxDirectoryGrants.acquire()
                defer { withExtendedLifetime(directoryLease) {} }
                guard data.count <= 8192 else { throw AIUsageError.invalidData }
                let credential = try JSONDecoder().decode(AIUsageCredential.self, from: data)
                let record = try await self.engine().connectOpenAI(credential)
                reply(try JSONEncoder().encode(record), nil)
            } catch { reply(nil, (error as? AIUsageError ?? .network).rawValue) }
        }
    }
    func configureAIUsage(_ data: Data, reply: @escaping (String?) -> Void) {
        do {
            guard data.count <= 8192 else { throw AIUsageError.invalidData }
            let config = try JSONDecoder().decode(AIUsageConfiguration.self, from: data)
            try engine().configure(config)
            reply(nil)
        } catch { reply((error as? AIUsageError ?? .keychain).rawValue) }
    }
    func disconnectAIUsage(_ raw: String, reply: @escaping (String?) -> Void) {
        do {
            guard let kind = AIUsageKind(rawValue: raw) else { throw AIUsageError.invalidData }
            try engine().disconnect(kind); reply(nil)
        } catch { reply((error as? AIUsageError ?? .keychain).rawValue) }
    }
}
