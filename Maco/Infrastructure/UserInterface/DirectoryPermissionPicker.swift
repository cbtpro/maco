import AppKit
import Foundation

/// Explicit, bounded feature authorization; no filesystem work occurs if the picker is cancelled.
@MainActor
enum DirectoryPermissionPicker {
    static func authorize(_ expected: URL, message: String, prompt: String, readOnly: Bool = true) throws -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.directoryURL = expected
        panel.message = L10n.tr(message); panel.prompt = L10n.tr(prompt)
        guard panel.runModal() == .OK, let selected = panel.url else { return false }
        guard selected.resolvingSymlinksInPath() == expected.resolvingSymlinksInPath() else {
            throw SandboxDirectoryGrantError(message: L10n.tr("请选择界面指定的目录。") + "\n" + expected.path)
        }
        let active = selected.startAccessingSecurityScopedResource()
        defer { if active { selected.stopAccessingSecurityScopedResource() } }
        let key = "feature_authorized_directories"
        let previous = UserDefaults.standard.data(forKey: key)
        guard previous == nil || previous!.count <= SandboxDirectoryGrants.maximumBytes else { throw DirectoryAccessError.changedBookmark }
        var values = try previous.map { try JSONDecoder().decode([String: DirectoryLocation].self, from: $0) } ?? [:]
        let location = try SecurityScopedDirectoryAccess.location(selected, readOnly: readOnly)
        values[location.path] = location
        guard values.count <= SandboxDirectoryGrants.maximumLocations else { throw DirectoryAccessError.changedBookmark }
        let data = try JSONEncoder().encode(values)
        guard data.count <= SandboxDirectoryGrants.maximumBytes else { throw DirectoryAccessError.changedBookmark }
        UserDefaults.standard.set(data, forKey: key)
        return true
    }
}
