import AppKit
import Foundation

enum BrowserProfileDiscovery {
    static func profiles(home: URL = FileManager.default.homeDirectoryForCurrentUser, running: Set<String>? = nil) -> [BrowserStorageProfile] {
        let running = running ?? Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let base = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        var profiles: [BrowserStorageProfile] = []
        for browser in ChromiumBrowser.allCases {
            let root = base.appendingPathComponent(browser.relativeDirectory, isDirectory: true)
            let children = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            for child in children.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                let name = child.lastPathComponent
                guard validDirectory(name), (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      FileManager.default.fileExists(atPath: child.appendingPathComponent("Local Storage/leveldb/CURRENT").path) else { continue }
                profiles.append(.init(browser: browser, directory: name, running: running.contains(browser.bundleIdentifier)))
                if profiles.count >= 128 { return profiles }
            }
        }
        return profiles
    }
    static func validDirectory(_ value: String) -> Bool {
        value == "Default" || value.range(of: #"^Profile [0-9]{1,6}$"#, options: .regularExpression) != nil
    }
    static func source(_ id: String, home: URL = FileManager.default.homeDirectoryForCurrentUser, running: Set<String>? = nil) throws -> URL {
        guard let profile = profiles(home: home, running: running).first(where: { $0.id == id }) else { throw BrowserStorageError.unavailable }
        guard !profile.running else { throw BrowserStorageError.running }
        return home.appendingPathComponent("Library/Application Support/" + profile.browser.relativeDirectory)
            .appendingPathComponent(profile.directory).appendingPathComponent("Local Storage/leveldb")
    }
}
