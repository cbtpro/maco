import AppKit
import Foundation

enum MeetingLink {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func first(in fields: [String]) -> URL? {
        for field in fields {
            let range = NSRange(field.startIndex..<field.endIndex, in: field)
            let matches = detector?.matches(in: field, range: range).compactMap(\.url) ?? []
            let direct = URL(string: field.trimmingCharacters(in: .whitespacesAndNewlines))
            for candidate in matches + (direct.map { [$0] } ?? []) {
                if isRecognized(candidate) { return candidate }
            }
        }
        return nil
    }

    @MainActor
    static func open(_ url: URL) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" { return }
        #endif
        let preferred = preferredURL(for: url) { scheme in
            guard let probe = URL(string: "\(scheme)://") else { return false }
            return NSWorkspace.shared.urlForApplication(toOpen: probe) != nil
        }
        NSWorkspace.shared.open(preferred)
    }

    @MainActor
    static func copy(_ url: URL) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" { return }
        #endif
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    private static func isRecognized(_ original: URL) -> Bool {
        let scheme = original.scheme?.lowercased() ?? ""
        if ["zoommtg", "msteams", "chime"].contains(scheme) { return true }
        guard ["http", "https"].contains(scheme),
              let components = URLComponents(url: original, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil else { return false }
        let host = (components.host ?? "").lowercased()
        if hostIs(host, "safelinks.protection.outlook.com") {
            // Keep the original Safe Links URL so Microsoft's click-time checks still apply.
            guard scheme == "https",
                  let wrapped = components.queryItems?.first(where: { $0.name.lowercased() == "url" })?.value,
                  let target = URL(string: wrapped) else { return false }
            return isNamedWebMeeting(target)
        }
        if scheme == "https", host.hasPrefix("bigbluebutton.") || host.hasPrefix("bbb.") {
            return true
        }
        return isNamedWebMeeting(original)
    }

    static func preferredURL(for url: URL, clientAvailable: (String) -> Bool) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil else { return url }
        let host = (components.host ?? "").lowercased()
        let path = components.path
        if (hostIs(host, "zoom.us") || hostIs(host, "zoomgov.com")),
           ["/j/", "/s/", "/w/"].contains(where: { path.hasPrefix($0) }),
           clientAvailable("zoommtg") {
            let conferenceID = String(path.dropFirst(3))
            guard !conferenceID.isEmpty else { return url }
            components.scheme = "zoommtg"
            components.path = "/join"
            components.queryItems = [URLQueryItem(name: "confno", value: conferenceID)] + (components.queryItems ?? [])
            return components.url ?? url
        }
        if ((hostIs(host, "teams.microsoft.com") && (path.hasPrefix("/l/meetup-join/") || path.hasPrefix("/meet/")))
            || (hostIs(host, "teams.live.com") && path.hasPrefix("/meet/"))),
           clientAvailable("msteams") {
            components.scheme = "msteams"
            components.port = nil
            if hostIs(host, "teams.microsoft.com") { components.host = nil }
            return components.url ?? url
        }
        return url
    }

    private static func isNamedWebMeeting(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              components.user == nil, components.password == nil else { return false }
        let host = (components.host ?? "").lowercased()
        let path = components.path
        if hostIs(host, "zoom.us") || hostIs(host, "zoomgov.com") {
            return ["/j/", "/s/", "/w/", "/my/"].contains { path.hasPrefix($0) }
        }
        if hostIs(host, "teams.microsoft.com") {
            return path.hasPrefix("/l/meetup-join/") || path.hasPrefix("/meet/")
        }
        if hostIs(host, "teams.live.com") { return path.hasPrefix("/meet/") }
        if ["chime.aws", "meet.google.com", "hangouts.google.com", "webex.com",
            "meet.jit.si", "indigo.collocall.de", "public.senfcall.de"].contains(where: { hostIs(host, $0) }) {
            return true
        }
        return (hostIs(host, "gotomeeting.com") && path.hasPrefix("/join"))
            || (hostIs(host, "ringcentral.com") && path.hasPrefix("/j"))
            || (hostIs(host, "bigbluebutton.org") && path.hasPrefix("/gl"))
            || (hostIs(host, "facetime.apple.com") && path.hasPrefix("/join"))
            || (hostIs(host, "workplace.com") && path.hasPrefix("/meet"))
            || (hostIs(host, "youcanbook.me") && path.hasPrefix("/zoom/"))
            || (hostIs(host, "vk.com") && path.hasPrefix("/call/"))
            || (hostIs(host, "max.ru") && path.hasPrefix("/joincall/"))
            || (hostIs(host, "ktalk.ru") && host != "ktalk.ru" && url.pathComponents.count == 2)
    }

    private static func hostIs(_ host: String, _ domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }
}
