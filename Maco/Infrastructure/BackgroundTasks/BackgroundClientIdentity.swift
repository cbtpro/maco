import Foundation
import Security

/// OS-enforced peer requirements work inside App Sandbox and bind checks to the
/// actual XPC peer instead of looking up a potentially reused process identifier.
enum BackgroundClientIdentity {
    static func requirement(identifier: String, team: String) -> String? {
        guard identifier.utf8.count <= 255, team.utf8.count <= 32, identifier.range(of: #"^[A-Za-z0-9.-]+$"#, options: .regularExpression) != nil,
              team.range(of: #"^[A-Z0-9]+$"#, options: .regularExpression) != nil else { return nil }
        return "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
    }
    static func accepts(_ connection: NSXPCConnection, parent: String, team: String) -> Bool {
        guard connection.effectiveUserIdentifier == getuid(), let expression = requirement(identifier: parent, team: team) else { return false }
        connection.setCodeSigningRequirement(expression)
        return true
    }
}
