import Foundation

/// Quote a single POSIX shell argument. This does not execute commands.
enum ShellArgument {
    static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }
}
