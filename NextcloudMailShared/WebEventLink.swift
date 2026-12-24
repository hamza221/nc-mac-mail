// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// An event's address in the web calendar, taken apart.
///
/// The Calendar app and the server write these: `edit/<object>` and `edit/<object>/<recurrence>`,
/// what the browser's address bar has (`dayGridMonth/now/edit/popover/<object>/<recurrence>`), and
/// `object/<uid>`, the permanent one. `<object>` is the CalDAV path in base64.
///
/// Reading one says nothing about whether the server is one the user has. That is for whoever opens
/// it to check.
nonisolated struct WebEventLink: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        /// The object's CalDAV path, as the link spells it.
        case path(String)
        case uid(String)
    }

    let url: URL
    let target: Target
    /// The original start of one occurrence. Nil for "next".
    let recurrence: Date?
    /// What is before `/apps/calendar`, without `index.php`: empty, or `/nextcloud`.
    let webRoot: String

    private static let maximumLength = 4_096

    init?(url: URL) {
        guard url.absoluteString.utf8.count <= Self.maximumLength,
            url.user(percentEncoded: true) == nil, url.password(percentEncoded: true) == nil,
            url.host(percentEncoded: false)?.isEmpty == false
        else { return nil }
        let parts = url.path(percentEncoded: true).split(separator: "/").map(String.init)
        guard let app = parts.indices.dropLast().first(where: { parts[$0] == "apps" && parts[$0 + 1] == "calendar" })
        else { return nil }
        var root = parts[..<app]
        if root.last == "index.php" { root.removeLast() }

        var rest = parts[(app + 2)...].compactMap(\.removingPercentEncoding)
        // The view and day around the event.
        if rest.count == 6, rest[2] == "edit" { rest = ["edit", rest[4], rest[5]] }
        guard rest.count == 2 || rest.count == 3 else { return nil }
        switch rest[0] {
        case "edit":
            guard let data = Data(base64Encoded: Self.padded(rest[1])), let path = String(data: data, encoding: .utf8),
                path.hasPrefix("/"), path.contains("/remote.php/dav/calendars/"), !path.contains("/../"),
                !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { return nil }
            target = .path(path)
        case "object":
            guard !rest[1].isEmpty else { return nil }
            target = .uid(rest[1])
        default:
            return nil
        }
        if rest.count == 3, rest[2] != "next" {
            guard let seconds = Int64(rest[2]), abs(seconds) < 1 << 40 else { return nil }
            recurrence = Date(timeIntervalSince1970: TimeInterval(seconds))
        } else {
            recurrence = nil
        }
        self.url = url
        webRoot = root.isEmpty ? "" : "/" + root.joined(separator: "/")
    }

    /// Whether this is on the server at `address`, as a login stores it.
    func isOn(server address: String) -> Bool {
        guard let server = URL(string: address), let scheme = server.scheme?.lowercased() else { return false }
        var root = server.path(percentEncoded: true)
        while root.hasSuffix("/") { root.removeLast() }
        return scheme == url.scheme?.lowercased() && Self.port(server) == Self.port(url) && root == webRoot
            && server.host(percentEncoded: false)?.lowercased() == url.host(percentEncoded: false)?.lowercased()
    }

    private static func port(_ url: URL) -> Int? { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }

    /// Mail programs drop the `=` at the end of a link.
    private static func padded(_ text: String) -> String {
        let text = text.replacingOccurrences(of: "=", with: "")
        return text + String(repeating: "=", count: (4 - text.count % 4) % 4)
    }
}

/// What another app handed over to be made into an event.
nonisolated struct EventText: Equatable, Sendable {
    var title: String?
    var text: String?
    var urls: [String] = []
}
