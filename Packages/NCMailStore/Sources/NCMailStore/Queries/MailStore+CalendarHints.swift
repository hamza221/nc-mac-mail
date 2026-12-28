// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import GRDB

/// An event as one login knows it: two logins can have a copy of the same one each.
public struct InvitationKey: Sendable, Hashable {
    public var loginId: Int64
    public var uid: String

    public init(loginId: Int64, uid: String) {
        self.loginId = loginId
        self.uid = uid
    }
}

/// What the mirror has about one event that somebody mailed about.
public struct InvitationFacts: Sendable, Equatable {
    /// Every message about it, oldest first.
    public var messages: [InvitationMessageRecord] = []
    /// Its copies in the login's calendars, the user's own first.
    public var objects: [CalendarObjectRecord] = []
}

/// The invitations among the rows of a message list.
public struct InvitationWindow: Sendable, Equatable {
    /// By local `message.id`. A row that carries none is absent.
    public var rows: [Int64: InvitationKey] = [:]
    /// The receiving mail account for each message in `rows`.
    public var accountIds: [Int64: Int64] = [:]
    public var facts: [InvitationKey: InvitationFacts] = [:]
}

extension MailStore {
    /// The invitations among some messages, live, in at most four queries whatever their number.
    ///
    /// Most windows have none. Then it ends after a look at the rows' own column, and because an
    /// observation follows only what it read, no body that arrives and no event that syncs wakes it.
    public func observeInvitations(messageIds: [Int64]) -> StoreObservation<InvitationWindow> {
        observation { db in try Self.fetchInvitations(db, messageIds: messageIds) }
    }

    static func fetchInvitations(_ db: Database, messageIds: [Int64]) throws -> InvitationWindow {
        var window = InvitationWindow()
        guard !messageIds.isEmpty else { return window }
        let carriers = try Row.fetchAll(
            db,
            sql: """
                SELECT id, accountId, invitationUID FROM message
                 WHERE id IN \(databaseQuestionMarks(count: messageIds.count)) AND invitationUID IS NOT NULL
                """, arguments: StatementArguments(messageIds))
        guard !carriers.isEmpty else { return window }

        let logins = try Row.fetchAll(
            db,
            sql: """
                SELECT a.id AS accountId, l.id AS loginId FROM account a
                  JOIN login l ON l.serverURL = a.serverURL AND l.loginName = a.loginName
                """
        ).reduce(into: [Int64: Int64]()) { $0[$1["accountId"]] = $1["loginId"] as Int64 }
        for row in carriers {
            let accountId: Int64 = row["accountId"]
            guard let loginId = logins[accountId] else { continue }
            let messageId: Int64 = row["id"]
            let key = InvitationKey(loginId: loginId, uid: row["invitationUID"])
            window.rows[messageId] = key
            window.accountIds[messageId] = accountId
            window.facts[key] = InvitationFacts()
        }

        let uids = Array(Set(window.facts.keys.map(\.uid)))
        let marks = databaseQuestionMarks(count: uids.count)
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT m.id, m.messageId, m.mailboxId, m.subject, m.fromEmail, m.fromLabel, m.sentAt,
                       b.schedulingJSON, m.accountId, m.invitationUID
                  FROM message m LEFT JOIN messageBody b ON b.messageId = m.id
                 WHERE m.invitationUID IN \(marks)
                 ORDER BY m.sentAt, m.id
                """, arguments: StatementArguments(uids))
        {
            guard let loginId = logins[row["accountId"]] else { continue }
            let key = InvitationKey(loginId: loginId, uid: row["invitationUID"])
            window.facts[key]?.messages.append(try InvitationMessageRecord(row: row))
        }
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT o.*, c.loginId AS ownerLoginId FROM calendarObject o JOIN calendar c ON c.id = o.calendarId
                 WHERE o.uid IN \(marks) AND NOT c.isRemoved
                 ORDER BY \(bestCopyFirst)
                """, arguments: StatementArguments(uids))
        {
            let key = InvitationKey(loginId: row["ownerLoginId"], uid: row["uid"])
            window.facts[key]?.objects.append(try CalendarObjectRecord(row: row))
        }
        return window
    }

    /// ``observeCalendarObjects(overlapping:loginId:)`` for several times at once. What lies between
    /// them is not read, so two invitations half a year apart do not cost half a year.
    public func observeCalendarObjects(
        overlappingAnyOf ranges: [Range<Int64>]
    ) -> StoreObservation<[CalendarObjectRecord]> {
        observation { db in
            guard !ranges.isEmpty else { return [] }
            let list = try String(
                decoding: JSONEncoder().encode(
                    ranges.map { [$0.lowerBound - Self.rangeSlack, $0.upperBound + Self.rangeSlack] }), as: UTF8.self)
            return try CalendarObjectRecord.fetchAll(
                db, sql: Self.rangesSQL, arguments: ["ranges": list, "loginId": nil])
        }
    }

    /// One seek for each range, and one for the series without an end. `CROSS JOIN` is SQLite's way to
    /// fix the order: it has no idea how short the list is.
    static let rangesSQL = """
        SELECT * FROM calendarObject WHERE id IN (
            SELECT o.id FROM json_each(:ranges) r CROSS JOIN calendarObject o
             WHERE o.lastEnd >= json_extract(r.value, '$[0]') AND o.firstStart < json_extract(r.value, '$[1]')
            UNION
            SELECT o.id FROM calendarObject o
             WHERE o.lastEnd IS NULL
               AND o.firstStart < (SELECT max(json_extract(value, '$[1]')) FROM json_each(:ranges)))
           AND calendarId IN (\(shownCalendars))
         ORDER BY firstStart, id
        """

    /// The events some messages are about, live: those their invitations are for, then those that were
    /// made from one of them, which carry its link.
    ///
    /// The second half reads the text of every event, because no column holds the link. It is for one
    /// open message and not for a list (measured in `CalendarPerformanceTests`).
    ///
    /// - Parameter link: the message's id as links to it spell it, escaped.
    public func observeCalendarObjects(
        aboutMessages messageIds: [Int64], link: String?, loginId: Int64
    ) -> StoreObservation<[CalendarObjectRecord]> {
        observation { db in
            let uids = try String.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT invitationUID FROM message
                     WHERE id IN \(databaseQuestionMarks(count: messageIds.count)) AND invitationUID IS NOT NULL
                    """, arguments: StatementArguments(messageIds))
            var objects = try CalendarObjectRecord.fetchAll(
                db,
                sql: """
                    SELECT o.* FROM calendarObject o JOIN calendar c ON c.id = o.calendarId
                     WHERE o.uid IN \(databaseQuestionMarks(count: uids.count)) AND c.loginId = ? AND NOT c.isRemoved
                     ORDER BY \(Self.bestCopyFirst)
                    """, arguments: StatementArguments(uids) + [loginId])
            if let link, !link.isEmpty {
                let known = Set(objects.map(\.id))
                objects += try CalendarObjectRecord.fetchAll(db, sql: Self.linkedSQL, arguments: [loginId, link])
                    .filter { !known.contains($0.id) }
            }
            return objects
        }
    }

    /// The text is unfolded first: a long id is broken over lines.
    static let linkedSQL = """
        SELECT o.* FROM calendarObject o JOIN calendar c ON c.id = o.calendarId
         WHERE c.loginId = ? AND NOT c.isRemoved AND o.component = 'VEVENT'
           AND instr(replace(o.ics, char(13, 10, 32), ''), ?) > 0
         ORDER BY \(bestCopyFirst)
        """
}

// MARK: - Who is who on the server

extension MailStore {
    /// The part of an address book's URL that says that it is the server's list of its users. A card's
    /// `UID` in it is the user's id (ADR-0097).
    private static let isSystemBook = "b.url LIKE '%/z-server-generated--system%'"

    /// The users of the login's own server that some addresses belong to, by the lowercased address.
    /// An address that is nobody's here is absent.
    public func serverUsers(withEmails emails: [String], loginId: Int64) async throws -> [String: String] {
        guard !emails.isEmpty else { return [:] }
        return try await dbQueue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT lower(e.email) AS email, c.uid FROM contactEmail e
                      JOIN contact c ON c.id = e.contactId
                      JOIN addressBook b ON b.id = c.addressBookId
                     WHERE e.email COLLATE NOCASE IN \(databaseQuestionMarks(count: emails.count))
                       AND b.loginId = ? AND \(Self.isSystemBook) AND c.uid IS NOT NULL
                    """, arguments: StatementArguments(emails) + [loginId]
            ).reduce(into: [:]) { $0[$1["email"]] = $1["uid"] as String }
        }
    }

    /// The first address of each of some users of the login's own server, by their id. A user whose
    /// address the server does not tell is absent.
    public func emails(ofServerUsers userIds: [String], loginId: Int64) async throws -> [String: String] {
        guard !userIds.isEmpty else { return [:] }
        return try await dbQueue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT c.uid, e.email FROM contact c
                      JOIN contactEmail e ON e.contactId = c.id
                      JOIN addressBook b ON b.id = c.addressBookId
                     WHERE c.uid IN \(databaseQuestionMarks(count: userIds.count))
                       AND b.loginId = ? AND \(Self.isSystemBook)
                     ORDER BY e.position DESC
                    """, arguments: StatementArguments(userIds) + [loginId]
            ).reduce(into: [:]) { $0[$1["uid"]] = $1["email"] as String }
        }
    }

    /// The person with this `UID` in one of the login's address books, for a birthday, whose event has
    /// the card's.
    public func contact(uid: String, loginId: Int64) async throws -> ContactRecord? {
        try await dbQueue.read { db in
            try ContactRecord.fetchOne(
                db,
                sql: """
                    SELECT c.* FROM contact c JOIN addressBook b ON b.id = c.addressBookId
                     WHERE c.uid = ? AND b.loginId = ? AND b.isEnabled AND NOT c.isGroup
                     ORDER BY b.sharedBy IS NOT NULL, b.position, c.id LIMIT 1
                    """, arguments: [uid, loginId])
        }
    }
}
