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

    /// Reads the home and merges it. What a waiting write says about a calendar wins over the
    /// listing, which does not know it yet: one made here is kept, one deleted here stays away,
    /// and an edited property keeps its new value. Everything else follows the server.
    ///
    /// - Returns: the listed calendars to mirror, as they now stand.
    func run(
        _ home: Home, pendingWrites: @Sendable () async throws -> [DAVWrite]
    ) async throws -> [Listed] {
        // Before the queue: a calendar made after this is not missing from the listing, it is new.
        let removable = Set(try await store.calendars(loginId: loginId).compactMap(\.id))
        // Read on both sides of the request: a write sent while the answer was on its way is in
        // the first only, and the answer may be from before it.
        let before = try await pendingWrites()
        let listing = try await client.calendarHome(home.url)
        let writes = WaitingWrites(try await before + pendingWrites())
        var home = home
        if home.delegator == nil, let id = writes.defaultCalendarId, let chosen = try await store.calendar(id: id) {
            home.defaultCalendar = URL(string: chosen.url)
        }

        let delegatorURL = home.delegator?.absoluteString
        var tokens: [String: String] = [:]
        var rows: [CalendarRecord] = []
        for (index, calendar) in listing.calendars.enumerated() {
            let path = WaitingWrites.path(of: calendar.url)
            // Shared by the login to its own delegator: it is in the login's home already, and
            // mirrored twice every event in it would be drawn twice.
            if home.delegator != nil, isOwn(calendar.ownerPrincipal) { continue }
            // Its row is there and hidden, for as long as the deletion can be discarded. Without
            // one the deletion has just gone through.
            if let deletion = writes.deletions[path], try await !hasRow(deletion) { continue }
            let url = collectionURLString(calendar.url)
            tokens[url] = calendar.syncToken
            let row = row(calendar, url: url, position: index, home: home)
            rows.append(writes.changes[path]?.applied(to: row) ?? row)
        }
        // Not listed yet, and somebody may already have put events in it.
        let listed = Set(rows.map(\.url))
        let made = try await store.calendars(loginId: loginId).filter { calendar in
            guard calendar.delegatorURL == delegatorURL, !listed.contains(calendar.url),
                let url = URL(string: calendar.url)
            else { return false }
            return writes.creations.contains(WaitingWrites.path(of: url))
        }
        // The store leaves out what is deleted here.
        return try await store.syncCalendars(
            rows + made, loginId: loginId, delegatorURL: delegatorURL, removable: removable
        )
        .filter { $0.delegatorURL == delegatorURL && listed.contains($0.url) }
        .map { Listed(row: $0, syncToken: tokens[$0.url]) }
    }

    private func hasRow(_ write: DAVWrite) async throws -> Bool {
        guard let id = write.payload.calendarId else { return false }
        return try await store.calendar(id: id) != nil
    }

    /// The writes of calendars themselves, by path.
    private struct WaitingWrites {
        var creations: Set<String> = []
        var deletions: [String: DAVWrite] = [:]
        var changes: [String: CalendarChange] = [:]
        /// The last one chosen for invitations.
        var defaultCalendarId: Int64?

        init(_ writes: [DAVWrite]) {
            for write in writes {
                if write.kind == .calendarDefault { defaultCalendarId = write.payload.calendarId }
                guard write.kind.isCalendarCollection, let path = write.payload.href.map(Self.path) else { continue }
                switch write.kind {
                case .calendarCollectionDelete: deletions[path] = write
                case _ where write.kind.makesCalendar: creations.insert(path)
                default: break
                }
                if let change = write.payload.calendarChange {
                    changes[path] = changes[path]?.merging(change) ?? change
                }
            }
        }

        static func path(of url: URL) -> String { path(url.path(percentEncoded: true)) }

        private static func path(_ href: String) -> String { href.hasSuffix("/") ? href : href + "/" }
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
}
