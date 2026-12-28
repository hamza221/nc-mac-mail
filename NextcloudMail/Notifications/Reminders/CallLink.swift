// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// The link to an event's call, for the Join action.
///
/// The text comes from whoever sent the invitation, and Join opens it with one click, so this is
/// strict: https only, no user name in the address, and outside the fields made for a link only the
/// services known to be calls. A look-alike such as `zoom.us.example.com` is not one of them.
nonisolated enum CallLink {
    /// - Parameter ownHosts: the hosts of the signed-in servers, where `/call/…` is a Talk room.
    static func find(in component: ICalComponent, ownHosts: Set<String>) -> URL? {
        // RFC 7986: this property has no other use.
        for property in component.properties("CONFERENCE") {
            if let url = web(property.rawValue) { return url }
        }
        let event = ICalEvent(component: component)
        // Somebody who puts nothing but a link where the room goes means the room.
        if let url = event.location.flatMap(web) { return url }
        let texts = [event.location, component.property("URL")?.rawValue, event.eventDescription]
        for text in texts.compactMap(\.self) {
            if let url = links(in: text).first(where: { isCall($0, ownHosts: ownHosts) }) { return url }
        }
        return nil
    }

    /// The address in `text`, if that is all there is and it is safe to open.
    static func web(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= maximumLength,
            !text.unicodeScalars.contains(where: {
                CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
            }),
            let url = URL(string: text), url.scheme?.lowercased() == "https",
            // `https://zoom.us@example.com` goes to example.com.
            url.user(percentEncoded: true) == nil, url.password(percentEncoded: true) == nil,
            let host = url.host(percentEncoded: false), !host.isEmpty
        else { return nil }
        return url
    }

    private static let maximumLength = 2_048
    /// The most of a description that is searched, in characters.
    private static let searched = 20_000

    private static func links(in text: String) -> [URL] {
        var rest = text.prefix(searched)
        var found: [URL] = []
        while let start = rest.range(of: "https://", options: .caseInsensitive) {
            let end =
                rest[start.lowerBound...].firstIndex { $0.isWhitespace || "<>\"'\\".contains($0) } ?? rest.endIndex
            var link = rest[start.lowerBound..<end]
            while let last = link.last, ".,;:!?)]}*_".contains(last) { link.removeLast() }
            // Outlook and Google write descriptions in HTML.
            if let url = web(link.replacingOccurrences(of: "&amp;", with: "&")) { found.append(url) }
            rest = rest[max(end, start.upperBound)...]
        }
        return found
    }

    private static func isCall(_ url: URL, ownHosts: Set<String>) -> Bool {
        guard let host = url.host(percentEncoded: false)?.lowercased() else { return false }
        let path = url.path(percentEncoded: false)
        let parts = path.split(separator: "/")
        if ownHosts.contains(host) {
            return parts.count >= 2 && parts[parts.count - 2] == "call"
        }
        guard !parts.isEmpty else { return false }
        if host == "zoom.us" || host.hasSuffix(".zoom.us") || host == "zoomgov.com" || host.hasSuffix(".zoomgov.com") {
            // The rest of a Zoom invitation links to phone numbers and help.
            return ["j", "my", "s", "w", "wc"].contains(parts[0])
        }
        return exactHosts.contains(host) || domains.contains { host.hasSuffix("." + $0) }
    }

    private static let exactHosts: Set<String> = [
        "meet.google.com", "teams.microsoft.com", "teams.live.com", "meet.jit.si", "8x8.vc", "whereby.com",
        "facetime.apple.com", "join.skype.com", "gotomeet.me", "meet.goto.com", "global.gotomeeting.com",
        "app.chime.aws",
    ]
    private static let domains = ["webex.com", "whereby.com", "bluejeans.com"]
}
