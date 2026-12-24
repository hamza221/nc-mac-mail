// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import NCMailCore
internal import NCMailNet
internal import NCMailStore

/// Merges the calendars of one home into `calendar`: the login's own home, or the home of
/// somebody who delegated to it.
struct CalendarListSync: Sendable {
    /// Whose home is read, and what the rows need to know about it.
    struct Home: Sendable {
        var url: URL
        /// Nil for the login's own home. Otherwise the principal it belongs to, which is also
        /// what `calendar.delegatorURL` holds.
        var delegator: URL?
        /// Where invitations to the login land. Only known, and only asked for, in its own home.
        var defaultCalendar: URL?
    }

    /// A calendar to mirror, with the token the server listed for it.
    struct Listed: Sendable {
        var row: CalendarRecord
        var syncToken: String?
    }

    let store: MailStore
    let client: DAVClient
    let loginId: Int64
    /// The login's own principal, `/remote.php/dav/principals/users/alice/`.
    let principal: URL
    let now: @Sendable () -> Date

    /// Reads the home and merges it, leaving alone every calendar a waiting write covers.
    ///
    /// - Parameter pending: the login's waiting and parked writes, read before this call.
    /// - Returns: the home's calendars as they now stand, without those a write covers.
    func run(_ home: Home, pending: [DAVWrite]) async throws -> [Listed] {
        let listing = try await client.calendarHome(home.url)
        let delegatorURL = home.delegator?.absoluteString
        let held = Set(pending.filter(\.kind.isCalendarCollection).flatMap(\.hrefs).map(Self.collectionPath))
        let isHeld = { (url: String) in URL(string: url).map { held.contains(Self.collectionPath(of: $0)) } ?? false }

        var tokens: [String: String] = [:]
        var rows: [CalendarRecord] = []
        for (index, calendar) in listing.calendars.enumerated() {
            let url = collectionURLString(calendar.url)
            // Shared by the login to its own delegator: it is in the login's home already, and
            // mirrored twice every event in it would be drawn twice.
            if home.delegator != nil, isOwn(calendar.ownerPrincipal) { continue }
            guard !isHeld(url) else { continue }
            tokens[url] = calendar.syncToken
            rows.append(row(calendar, url: url, position: index, home: home))
        }
        // A created calendar is not listed yet, and an edited one is listed as it was.
        let local = try await store.calendars(loginId: loginId)
            .filter { $0.delegatorURL == delegatorURL && isHeld($0.url) }
        let listed = Set(rows.map(\.url))
        return try await store.syncCalendars(rows + local, loginId: loginId, delegatorURL: delegatorURL)
            .filter { $0.delegatorURL == delegatorURL && listed.contains($0.url) }
            .map { Listed(row: $0, syncToken: tokens[$0.url]) }
    }

    /// An unanswered property becomes the column's "not known": nil where the column allows it,
    /// otherwise the value that promises nothing. Only ``CalendarRecord/isEnabled`` counts as
    /// true, because a calendar nobody has hidden is shown, on the web too.
    private func row(_ calendar: RemoteCalendar, url: String, position: Int, home: Home) -> CalendarRecord {
        CalendarRecord(
            loginId: loginId,
            url: url,
            displayName: calendar.displayName,
            color: calendar.color,
            // For a delegate, too: the server answers what the login may do, not the delegator.
            isWritable: calendar.canWrite ?? false,
            supportsEvents: calendar.components?.contains("VEVENT") ?? true,
            supportsTasks: calendar.components?.contains("VTODO") ?? true,
            isDefaultSchedule: home.defaultCalendar.map(collectionURLString) == url,
            position: calendar.order ?? position,
            fetchedAt: Int64(now().timeIntervalSince1970),
            isEnabled: calendar.isEnabled ?? true,
            sharedBy: isOwn(calendar.ownerPrincipal) ? nil : calendar.ownerPrincipal,
            ownerName: calendar.ownerDisplayName,
            canShare: calendar.canBeShared ?? false,
            canPublish: calendar.canBePublished ?? false,
            sharesJSON: Self.json(calendar.shares ?? []),
            publishURL: calendar.publishURL?.absoluteString,
            sourceURL: calendar.source?.absoluteString,
            isTransparent: calendar.isTransparent ?? false,
            defaultAlarmPartDay: calendar.defaultAlarmPartDay,
            defaultAlarmFullDay: calendar.defaultAlarmFullDay,
            isMuted: calendar.isMuted ?? false
        )
    }

    /// `principals/users/alice`, as `oc:owner-principal` spells it, against the login's URL.
    private func isOwn(_ owner: String?) -> Bool {
        guard let owner else { return false }
        let slashes = CharacterSet(charactersIn: "/")
        return principal.path(percentEncoded: false).trimmingCharacters(in: slashes)
            .hasSuffix("/" + owner.trimmingCharacters(in: slashes))
    }

    /// The same shares always make the same text, or every pass would write the row.
    private static func json(_ shares: [CalendarShare]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Strings and a Bool: there is nothing in a share that can fail to encode.
        return (try? encoder.encode(shares)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    private static func collectionPath(of url: URL) -> String { collectionPath(url.path(percentEncoded: true)) }

    private static func collectionPath(_ href: String) -> String { href.hasSuffix("/") ? href : href + "/" }
}
