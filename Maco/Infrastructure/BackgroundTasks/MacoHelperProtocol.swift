import Foundation

@objc protocol MacoHelperXPC: MacoDirectoryGrantXPC {
    func startVerification(_ data: Data, reply: @escaping (String?) -> Void)
    func verificationStatus(reply: @escaping (Data?) -> Void)
    func verificationManifestChunk(_ offset: Int, reply: @escaping (Data?) -> Void)
    func setVerificationPaused(_ paused: Bool)
    func cancelVerification()
    func systemSnapshot(reply: @escaping (Data?, String?) -> Void)
    func readSubscriptionUsage(reply: @escaping (Data?, String?) -> Void)
    func probeNetwork(_ data: Data, reply: @escaping (Data?, String?) -> Void)
    func startBackgroundJob(_ data: Data, reply: @escaping (String?) -> Void)
    func backgroundJobStatus(reply: @escaping (Data?) -> Void)
    func setBackgroundJobPaused(_ paused: Bool)
    func cancelBackgroundJob()
    func quitApplication(bundleIdentifier: String, applicationPath: String, profile: String, reply: @escaping (String?) -> Void)
    func stopDeveloperTasks(applicationPath: String, reply: @escaping (String?) -> Void)
    func inspectWallpaperCaches(reply: @escaping (Data?, String?) -> Void)
    func discoverMigrationCandidates(reply: @escaping (Data?, String?) -> Void)
    func checkMigrationProcesses(profile: String, applicationPath: String, sourcePath: String, originalPath: String?, forCacheCleanup: Bool, stopConflicts: Bool, reply: @escaping (String?) -> Void)
}
