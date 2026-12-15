import Darwin
import Foundation

struct WallpaperCacheLocation: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let path: String
    let requiresAdministrator: Bool
}

struct WallpaperCacheSummary: Codable, Identifiable, Equatable {
    enum State: String, Codable { case available, missing, unreadable }
    let location: WallpaperCacheLocation
    var bytes: Int64 = 0
    var allocatedBytes: Int64 = 0
    var files = 0
    var state: State = .available
    var issue: String?
    var id: String { location.id }
}

enum WallpaperCacheCatalog {
    static func locations(home: URL = UserDirectories.home) -> [WallpaperCacheLocation] {
        let system = "/Library/Application Support/com.apple.idleassetsd/Customer/"
        return ["4KSDR240FPS", "4KSDR", "4KHDR"].map {
            .init(id: $0, name: $0, path: system + $0, requiresAdministrator: true)
        } + [.init(id: "user-videos", name: "用户视频壁纸", path: home.appendingPathComponent("Library/Application Support/com.apple.wallpaper/aerials/videos").path, requiresAdministrator: false)]
    }
    static func isVideo(_ name: String, mode: mode_t) -> Bool {
        mode & S_IFMT == S_IFREG && ["mov", "mp4"].contains(URL(fileURLWithPath: name).pathExtension.lowercased())
    }

    /// Metadata-only, fixed shallow locations. No preferences, manifests, downloads, or deletion.
    static func scan(_ locations: [WallpaperCacheLocation] = locations()) -> [WallpaperCacheSummary] {
        locations.map { location in
            var summary = WallpaperCacheSummary(location: location)
            let fd = open(location.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else {
                summary.state = errno == ENOENT ? .missing : .unreadable
                if summary.state == .unreadable { summary.issue = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO).localizedDescription }
                return summary
            }
            guard let directory = fdopendir(fd) else { close(fd); summary.state = .unreadable; return summary }
            defer { closedir(directory) }
            var count = 0
            while true {
                errno = 0
                guard let next = readdir(directory) else {
                    if errno != 0 { summary.state = .unreadable; summary.issue = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO).localizedDescription }
                    break
                }
                let name = withUnsafePointer(to: &next.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
                }
                if name == "." || name == ".." { continue }
                count += 1
                guard count <= 10_000 else { summary.state = .unreadable; summary.issue = "目录条目超过扫描上限。"; break }
                var item = stat()
                guard fstatat(fd, name, &item, AT_SYMLINK_NOFOLLOW) == 0 else {
                    summary.state = .unreadable; summary.issue = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO).localizedDescription; break
                }
                if isVideo(name, mode: item.st_mode) {
                    summary.files += 1; summary.bytes += Int64(item.st_size); summary.allocatedBytes += Int64(item.st_blocks) * 512
                }
            }
            return summary
        }
    }

    static func command(for locations: [WallpaperCacheLocation] = locations()) -> String {
        "/bin/bash --noprofile --norc -c " + ShellArgument.quote(script(for: locations))
    }

    static func script(for locations: [WallpaperCacheLocation]) -> String {
        let program = """
        set -eu
        printf '%s\\n' 'Switch to a static wallpaper and non-aerial screen saver first.'
        printf '%s\\n' 'Only downloaded .mov/.mp4 files in the listed cache folders will be removed.'
        """
        var result = program + "\n"
        for location in locations {
            let root = ShellArgument.quote(location.path)
            let find = "/usr/bin/find " + root + " -maxdepth 1 -type f \\( -iname '*.mov' -o -iname '*.mp4' \\)"
            result += "if [ -d " + root + " ] && [ ! -L " + root + " ]; then\n"
            result += "  " + find + " -print\n"
            result += "fi\n"
        }
        result += """
        printf '%s' 'Type DELETE to remove these downloaded videos: '
        IFS= read -r maco_confirmation
        [ "$maco_confirmation" = DELETE ] || exit 1

        """
        for location in locations {
            let root = ShellArgument.quote(location.path)
            let prefix = location.requiresAdministrator ? "/usr/bin/sudo " : ""
            result += "if [ -d " + root + " ] && [ ! -L " + root + " ]; then\n"
            result += "  " + prefix + "/usr/bin/find " + root + " -maxdepth 1 -type f \\( -iname '*.mov' -o -iname '*.mp4' \\) -delete\nfi\n"
        }
        return result
    }
}
