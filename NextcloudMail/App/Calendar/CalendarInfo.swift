// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import NextcloudUI

/// What the interface knows about one calendar: the row's facts, with its name and colour ready
/// to draw.
///
/// Not the row itself. That also carries sync bookkeeping, which changes on every pass and would
/// redraw every calendar surface each time.
nonisolated struct CalendarInfo: Identifiable, Hashable, Sendable {
    /// The groups of the calendar list, in their order.
    enum Group: Hashable, Sendable {
        case own
        case shared
        /// The name of whoever delegated to the login.
        case delegated(String)
        case subscription
    }

    let id: Int64
    let loginId: Int64
    let name: String
    let color: NCRGB
    let isShown: Bool
    /// Events here never make the user busy.
    let isTransparent: Bool
    let group: Group
    /// Who owns it, when that is not the login.
    let ownerName: String?
    let isWritable: Bool
    let takesEvents: Bool
    let takesTasks: Bool
    /// Its reminders are switched off, on every device.
    let isMuted: Bool
    /// The user may share or publish it. The server says that of a calendar shared with write access as
    /// well, and then refuses; the web leaves those out too.
    let canShare: Bool
    /// The user shared it with somebody.
    let isShared: Bool
    /// The public link, while there is one.
    let publishURL: URL?
    /// Its address on the server, for other calendar apps.
    let url: String
    /// A board of the Deck app, whose cards the server shows as tasks. The web knows it by the same
    /// part of its address.
    let isDeck: Bool
    /// Whose home it is in, when somebody delegated it: a key of ``CalendarLogin/delegators``.
    let delegatorURL: String?

    /// Made by the server from the contacts.
    var isBirthdays: Bool { url.hasSuffix("/contact_birthdays/") }
    var isDelegated: Bool { delegatorURL != nil }

    init?(_ record: CalendarRecord) {
        guard let id = record.id else { return nil }
        self.id = id
        loginId = record.loginId
        let name = record.displayName ?? Self.lastPart(of: record.url)
        self.name = name
        color = Self.color(record.color) ?? NCUsernameColor.rgb(for: name)
        isShown = record.isEnabled
        isTransparent = record.isTransparent
        let owner = record.ownerName ?? record.sharedBy.map(Self.lastPart)
        group =
            if let delegator = record.delegatorURL {
                .delegated(Self.lastPart(of: delegator))
            } else if record.sourceURL != nil {
                .subscription
            } else if record.sharedBy != nil {
                .shared
            } else {
                .own
            }
        ownerName = group == .own ? nil : owner
        isWritable = record.isWritable
        takesEvents = record.supportsEvents
        takesTasks = record.supportsTasks
        isMuted = record.isMuted
        canShare = group == .own && (record.canShare || record.canPublish)
        isShared = record.sharesJSON != "[]"
        publishURL = record.publishURL.flatMap(URL.init(string:))
        url = record.url
        isDeck = record.url.contains("app-generated--deck--board")
        delegatorURL = record.delegatorURL
    }

    /// `#RRGGBBAA` and digits without a `#` are out there as well; the web client reads all of
    /// them and ignores the alpha.
    static func color(_ raw: String?) -> NCRGB? {
        guard let raw else { return nil }
        let digits = raw.hasPrefix("#") ? raw.dropFirst() : raw[...]
        return NCRGB(hex: String(digits.count == 8 ? digits.prefix(6) : digits))
    }

    private static func lastPart(of path: String) -> String {
        let last = path.split(separator: "/").last.map(String.init) ?? path
        return last.removingPercentEncoding ?? last
    }
}

/// One Nextcloud login with its calendars, in the server's order.
nonisolated struct CalendarLogin: Identifiable, Hashable, Sendable {
    /// `AccountSession.id`.
    let id: String
    let loginName: String
    /// The host, to tell two logins of the same name apart.
    let host: String
    var calendars: [CalendarInfo] = []
    /// Its row in the mirror, once that was read.
    var rowId: Int64?
    /// The user's addresses, lowercased: which attendee is "me".
    var addresses: Set<String> = []
    /// Where its web pages are.
    var server: URL?
    /// The addresses of everybody who delegated to the login, by their principal.
    var delegators: [String: Set<String>] = [:]
}
