// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// The addresses of one calendar that are handed to somebody or something else.
nonisolated struct CalendarLinks: Equatable, Sendable {
    /// For the user's own calendar apps. It asks for their password.
    let internalLink: URL?
    /// What another calendar app subscribes to. Anybody with it can read the calendar.
    let subscription: URL?
    /// The same for a browser. Needs the server's Calendar app.
    let page: URL?
    let embedCode: String?

    /// - Parameter hasPages: whether the server has the Calendar app, which draws the pages.
    init(_ calendar: CalendarInfo, server: URL?, hasPages: Bool) {
        internalLink = URL(string: calendar.url, relativeTo: server)?.absoluteURL
        guard let published = calendar.publishURL else {
            (subscription, page, embedCode) = (nil, nil, nil)
            return
        }
        // As the web client writes it.
        subscription = URL(string: published.absoluteString + "?export")
        let token = published.lastPathComponent
        func address(_ kind: String) -> URL? {
            guard hasPages, let server else { return nil }
            return CalendarWebLinks.page("calendar/\(kind)/\(token)", on: server)
        }
        page = address("p")
        embedCode = address("embed").map { #"<iframe width="400" height="215" src="\#($0.absoluteString)"></iframe>"# }
    }

    /// What **Copy Public Link** copies.
    var publicLink: URL? { page ?? subscription }

    /// A message with the link, for when the server cannot send one.
    func message(calendar name: String) -> URL? {
        guard let publicLink else { return nil }
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.queryItems = [
            URLQueryItem(name: "subject", value: String(localized: "Calendar “\(name)”")),
            URLQueryItem(name: "body", value: publicLink.absoluteString),
        ]
        // `mailto:` reads a plus as a plus, and a `&` in the name ends the field (RFC 6068).
        return parts.url
    }
}
