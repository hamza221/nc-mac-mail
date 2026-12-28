// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import GRDB

// MARK: - The calendar list

extension MailStore {
    /// Merges one home's calendar list with what CalDAV just enumerated, by URL, and answers
    /// with every calendar of the login as it now stands.
    ///
    /// A calendar keeps its id, its objects and its sync token. One the server no longer lists
    /// is deleted, and its objects, attendees and search rows go with it.
    ///
    /// - Parameter delegatorURL: whose home was listed: nil for the login's own, otherwise the
    ///   principal who delegated to it. Only that home's calendars can be deleted, so one home
    ///   that could not be reached does not cost another its events. Pass an empty list to
    ///   forget a delegator.
    /// - Parameter removable: the calendars that may be deleted for not being listed, read before
    ///   the server was asked. One made here since then cannot be in its answer. Nil for all.
    @discardableResult
    public func syncCalendars(
        _ calendars: [CalendarRecord], loginId: Int64, delegatorURL: String? = nil, removable: Set<Int64>? = nil
    ) async throws -> [CalendarRecord] {
        try await dbQueue.write { db in
            let listed = Set(calendars.map(\.url))
            let known = try CalendarRecord.fetchAll(
                db,
                sql: "SELECT * FROM calendar WHERE loginId = ? AND delegatorURL IS ?",
                arguments: [loginId, delegatorURL]
            )
            for calendar in known where !listed.contains(calendar.url) {
                if let removable, let id = calendar.id, !removable.contains(id) { continue }
                try calendar.delete(db)
            }
            for calendar in calendars {
                var row = calendar
                row.loginId = loginId
                row.delegatorURL = delegatorURL
                _ = try Self.merge(row, in: db)
            }
            return try Self.fetchCalendars(db, loginId: loginId)
        }
    }

    /// Writes one calendar, found by its URL: the local half of creating one or changing its
    /// name, colour or visibility. The sync token is kept, as in a list merge.
    @discardableResult
    public func upsert(calendar: CalendarRecord) async throws -> CalendarRecord {
        try await dbQueue.write { db in try Self.merge(calendar, in: db) }
    }

    /// Removes a calendar with everything in it.
    public func deleteCalendar(id: Int64) async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM calendar WHERE id = ?", arguments: [id])
        }
    }

    /// Stamps a completed `sync-collection` round: the token to resume from, and when. A nil
    /// token makes the next round a full one.
    public func setCalendarSyncToken(_ token: String?, lastSyncAt: Int64, calendarId: Int64) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "UPDATE calendar SET syncToken = ?, lastSyncAt = ? WHERE id = ?",
                arguments: [token, lastSyncAt, calendarId]
            )
        }
    }

    public func calendars(loginId: Int64) async throws -> [CalendarRecord] {
        try await dbQueue.read { db in try Self.fetchCalendars(db, loginId: loginId) }
    }

    public func calendar(id: Int64) async throws -> CalendarRecord? {
        try await dbQueue.read { db in
            try CalendarRecord.fetchOne(db, sql: "SELECT * FROM calendar WHERE id = ?", arguments: [id])
        }
    }

    public func observeCalendars(loginId: Int64) -> StoreObservation<[CalendarRecord]> {
        observation { db in try Self.fetchCalendars(db, loginId: loginId) }
    }

    private static func fetchCalendars(_ db: Database, loginId: Int64) throws -> [CalendarRecord] {
        try CalendarRecord.fetchAll(
            db,
            sql: """
                SELECT * FROM calendar WHERE loginId = ? AND NOT isRemoved
                 ORDER BY position, displayName COLLATE NOCASE, id
                """,
            arguments: [loginId]
        )
    }

    /// Only the columns that differ are written, so a list pass that changed nothing visible
    /// does not wake every observation of the objects under it.
    static func merge(_ calendar: CalendarRecord, in db: Database) throws -> CalendarRecord {
        var row = calendar
        let existing = try CalendarRecord.fetchOne(
            db,
            sql: "SELECT * FROM calendar WHERE loginId = ? AND url = ?",
            arguments: [calendar.loginId, calendar.url]
        )
        row.id = existing?.id
        row.syncToken = existing?.syncToken
        row.lastSyncAt = existing?.lastSyncAt
        row.isRemoved = existing?.isRemoved ?? false
        if let existing {
            try row.updateChanges(db, from: existing)
        } else {
            try row.insert(db)
        }
        return row
    }
}

// MARK: - Calendar objects

extension MailStore {
    /// Writes objects of one calendar with their attendees and search rows, in one
    /// transaction, and answers with their ids in the same order.
    ///
    /// `(calendarId, href)` finds an existing row, so an object keeps its id for as long as it
    /// stays where it is. The attendees and the search row are rewritten rather than merged,
    /// because the iCalendar text is the whole truth about both.
    @discardableResult
    public func upsert(calendarObjects objects: [CalendarObjectWrite], calendarId: Int64) async throws -> [Int64] {
        guard !objects.isEmpty else { return [] }
        return try await dbQueue.write { db in try Self.write(objects, calendarId: calendarId, in: db) }
    }

    static func write(
        _ objects: [CalendarObjectWrite], calendarId: Int64, in db: Database
    ) throws -> [Int64] {
        let write = try db.makeStatement(
            sql: """
                INSERT INTO calendarObject
                    (calendarId, href, etag, uid, component, summary, status, firstStart, lastEnd,
                     isAllDay, ownPartstat, ics)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (calendarId, href) DO UPDATE SET
                    etag = excluded.etag,
                    uid = excluded.uid,
                    component = excluded.component,
                    version = version + (ics <> excluded.ics),
                    summary = excluded.summary,
                    status = excluded.status,
                    firstStart = excluded.firstStart,
                    lastEnd = excluded.lastEnd,
                    isAllDay = excluded.isAllDay,
                    ownPartstat = excluded.ownPartstat,
                    ics = excluded.ics
                RETURNING id
                """
        )
        let clearAttendees = try db.makeStatement(sql: "DELETE FROM calendarAttendee WHERE objectId = ?")
        let addAttendee = try db.makeStatement(
            sql: """
                INSERT INTO calendarAttendee (objectId, position, email, name, partstat, isOrganizer)
                VALUES (?, ?, ?, ?, ?, ?)
                """
        )
        let clearSearch = try db.makeStatement(sql: "DELETE FROM calendarSearch WHERE rowid = ?")
        let addSearch = try db.makeStatement(
            sql: "INSERT INTO calendarSearch (rowid, title, location, description, people) VALUES (?, ?, ?, ?, ?)"
        )

        return try objects.map { object in
            guard
                let id = try Int64.fetchOne(
                    write,
                    arguments: [
                        calendarId, object.href, object.etag, object.uid, object.component, object.summary,
                        object.status, object.firstStart, object.lastEnd, object.isAllDay, object.ownPartstat,
                        object.ics,
                    ]
                )
            else { throw MailStoreError.rowVanished(table: "calendarObject", remoteId: calendarId) }

            try clearAttendees.execute(arguments: [id])
            for (position, person) in object.attendees.enumerated() {
                try addAttendee.execute(
                    arguments: [id, position, person.email, person.name, person.partstat, person.isOrganizer])
            }
            let people = object.attendees
                .map { person in person.name.map { "\($0) \(person.email)" } ?? person.email }
                .joined(separator: " ")
            try clearSearch.execute(arguments: [id])
            try addSearch.execute(
                arguments: [id, object.summary ?? "", object.location ?? "", object.description ?? "", people])
            return id
        }
    }

    /// Removes objects by the identity CalDAV reports deletions under. The attendees cascade
    /// and the trigger takes the search rows. An href the mirror does not hold is not an error.
    public func deleteCalendarObjects(hrefs: [String], calendarId: Int64) async throws {
        guard !hrefs.isEmpty else { return }
        try await dbQueue.write { db in
            let delete = try db.makeStatement(sql: "DELETE FROM calendarObject WHERE calendarId = ? AND href = ?")
            for href in hrefs { try delete.execute(arguments: [calendarId, href]) }
        }
    }

    /// What a full round compares the server's listing with: every mirrored href of one
    /// calendar and its ETag, which is empty for an object the server has not answered for.
    public func calendarObjectETags(calendarId: Int64) async throws -> [String: String] {
        try await dbQueue.read { db in
            let rows = try Row.fetchCursor(
                db,
                sql: "SELECT href, coalesce(etag, '') AS etag FROM calendarObject WHERE calendarId = ?",
                arguments: [calendarId]
            )
            return try rows.reduce(into: [:]) { $0[$1["href"]] = $1["etag"] as String }
        }
    }

    public func calendarObject(calendarId: Int64, href: String) async throws -> CalendarObjectRecord? {
        try await dbQueue.read { db in
            try CalendarObjectRecord.fetchOne(
                db,
                sql: "SELECT * FROM calendarObject WHERE calendarId = ? AND href = ?",
                arguments: [calendarId, href]
            )
        }
    }

    public func calendarObject(id: Int64) async throws -> CalendarObjectRecord? {
        try await dbQueue.read { db in
            try CalendarObjectRecord.fetchOne(db, sql: "SELECT * FROM calendarObject WHERE id = ?", arguments: [id])
        }
    }

    /// The people on one object, in the order the iCalendar text lists them.
    public func calendarAttendees(objectId: Int64) async throws -> [CalendarAttendeeRecord] {
        try await dbQueue.read { db in
            try CalendarAttendeeRecord.fetchAll(
                db,
                sql: "SELECT * FROM calendarAttendee WHERE objectId = ? ORDER BY position",
                arguments: [objectId]
            )
        }
    }
}

// MARK: - Calendar object queries

extension MailStore {
    /// How far a range is widened on each side. An all-day or floating time has no absolute
    /// instant, so its stored one can be up to a day away from where the display time zone
    /// puts it (ADR-0142).
    static let rangeSlack: Int64 = 86_400

    /// The objects of shown calendars whose first to last occurrence overlaps `range`, by
    /// start: the candidates for a day, week or month, for the recurrence engine to expand.
    ///
    /// Candidates and not events: the range is widened by a day on each side, and a yearly
    /// series is a candidate for every month between its first and last occurrence.
    ///
    /// - Parameters:
    ///   - range: unix seconds.
    ///   - loginId: nil for every login.
    public func calendarObjects(
        overlapping range: Range<Int64>, loginId: Int64? = nil
    ) async throws -> [CalendarObjectRecord] {
        try await dbQueue.read { db in try Self.fetchObjects(db, overlapping: range, loginId: loginId) }
    }

    /// ``calendarObjects(overlapping:loginId:)``, live. It fires for a changed object and for
    /// a calendar being shown or hidden.
    public func observeCalendarObjects(
        overlapping range: Range<Int64>, loginId: Int64? = nil
    ) -> StoreObservation<[CalendarObjectRecord]> {
        observation { db in try Self.fetchObjects(db, overlapping: range, loginId: loginId) }
    }

    /// Two seeks into `idxCalendarObjectRange`, one for the series that end after the range
    /// starts and one for those that never end. The `+` keeps SQLite from starting at
    /// `calendarId` instead, which would read every object of every shown calendar.
    private static func fetchObjects(
        _ db: Database, overlapping range: Range<Int64>, loginId: Int64?
    ) throws -> [CalendarObjectRecord] {
        try CalendarObjectRecord.fetchAll(
            db, sql: rangeSQL,
            arguments: [
                "from": range.lowerBound - rangeSlack, "to": range.upperBound + rangeSlack, "loginId": loginId,
            ])
    }

    static let rangeSQL = """
        SELECT * FROM calendarObject
         WHERE lastEnd >= :from AND firstStart < :to AND +calendarId IN (\(shownCalendars))
        UNION ALL
        SELECT * FROM calendarObject
         WHERE lastEnd IS NULL AND firstStart < :to AND +calendarId IN (\(shownCalendars))
         ORDER BY firstStart, id
        """

    static let shownCalendars =
        "SELECT id FROM calendar WHERE isEnabled AND NOT isRemoved AND (:loginId IS NULL OR loginId = :loginId)"

    /// Every copy of one event or task a login can see, the user's own first: the calendar
    /// invitations land in, then the login's own calendars, then those shared to it. Hidden
    /// calendars are included, because an invitation card has to know the answer given there.
    public func calendarObjects(uid: String, loginId: Int64) async throws -> [CalendarObjectRecord] {
        try await dbQueue.read { db in
            try CalendarObjectRecord.fetchAll(db, sql: Self.uidSQL, arguments: [uid, loginId])
        }
    }

    /// ``calendarObjects(uid:loginId:)``, live.
    public func observeCalendarObjects(uid: String, loginId: Int64) -> StoreObservation<[CalendarObjectRecord]> {
        observation { db in
            try CalendarObjectRecord.fetchAll(db, sql: Self.uidSQL, arguments: [uid, loginId])
        }
    }

    /// One object by UID, live: the first of ``calendarObjects(uid:loginId:)``. Nil while the
    /// login has none.
    public func observeCalendarObject(uid: String, loginId: Int64) -> StoreObservation<CalendarObjectRecord?> {
        observation { db in
            try CalendarObjectRecord.fetchOne(db, sql: Self.uidSQL + " LIMIT 1", arguments: [uid, loginId])
        }
    }

    private static let uidSQL = """
        SELECT o.* FROM calendarObject o JOIN calendar c ON c.id = o.calendarId
         WHERE o.uid = ? AND c.loginId = ? AND NOT c.isRemoved
         ORDER BY \(bestCopyFirst)
        """

    /// Which copy of an event speaks for the user, over `calendar c` and `calendarObject o`.
    static let bestCopyFirst = """
        c.isDefaultSchedule DESC, c.delegatorURL IS NOT NULL, c.sharedBy IS NOT NULL, c.isWritable DESC, c.position,
        o.id
        """

    /// The events that messages carry an invitation, answer or cancellation for, live: what a
    /// conversation is about. The best copy of each, by start.
    public func observeCalendarObjects(
        invitedBy messageIds: [Int64], loginId: Int64
    ) -> StoreObservation<[CalendarObjectRecord]> {
        observation { db in
            let list = try String(decoding: JSONEncoder().encode(messageIds), as: UTF8.self)
            let uids = try String.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT invitationUID FROM message
                     WHERE id IN (SELECT value FROM json_each(?)) AND invitationUID IS NOT NULL
                    """,
                arguments: [list])
            return try uids.compactMap {
                try CalendarObjectRecord.fetchOne(db, sql: Self.uidSQL + " LIMIT 1", arguments: [$0, loginId])
            }
            .sorted { ($0.firstStart ?? .max, $0.id) < ($1.firstStart ?? .max, $1.id) }
        }
    }

    /// The events of every login's own calendars that may still wait for the user's answer, by
    /// start, live. Hidden calendars are included: somebody is waiting all the same.
    ///
    /// Candidates and not invitations. `ownPartstat` speaks for the series, so a series with a date
    /// of its own is one whatever the column says, and the caller reads the dates.
    ///
    /// - Parameter endingAfter: leaves out what is over by then, unix seconds.
    public func observeUnansweredCalendarObjects(endingAfter: Int64) -> StoreObservation<[CalendarObjectRecord]> {
        observation { db in
            try CalendarObjectRecord.fetchAll(db, sql: Self.unansweredSQL, arguments: ["after": endingAfter])
        }
    }

    static let unansweredSQL = """
        SELECT * FROM calendarObject
         WHERE (lastEnd IS NULL OR lastEnd > :after) AND component = 'VEVENT'
           AND (ownPartstat = 'NEEDS-ACTION' OR (ownPartstat IS NOT NULL AND instr(ics, 'RECURRENCE-ID') > 0))
           AND coalesce(status, '') <> 'CANCELLED'
           AND +calendarId IN (
                SELECT id FROM calendar
                 WHERE isWritable AND NOT isRemoved AND sharedBy IS NULL AND delegatorURL IS NULL)
         ORDER BY firstStart, id
        """

    /// The objects of shown calendars that any of `addresses` attends or organises, by start,
    /// live: what a contact card shows. Pass every address of the contact.
    ///
    /// - Parameter endingAfter: leaves out objects whose last occurrence is over by then. Nil
    ///   keeps the past, which the last meeting needs.
    public func observeCalendarObjects(
        withAnyOf addresses: [String], endingAfter: Int64? = nil, loginId: Int64? = nil
    ) -> StoreObservation<[CalendarObjectRecord]> {
        let sql = """
            SELECT * FROM calendarObject
             WHERE id IN (
                    SELECT objectId FROM calendarAttendee
                     WHERE email COLLATE NOCASE IN (SELECT value FROM json_each(:addresses)))
               AND (:after IS NULL OR lastEnd IS NULL OR lastEnd > :after)
               AND +calendarId IN (\(Self.shownCalendars))
             ORDER BY firstStart, id
            """
        return observation { db in
            let list = try String(decoding: JSONEncoder().encode(addresses), as: UTF8.self)
            return try CalendarObjectRecord.fetchAll(
                db, sql: sql, arguments: ["addresses": list, "after": endingAfter, "loginId": loginId])
        }
    }

    /// The objects of shown calendars matching every word of `text` in the title, location,
    /// description or people, best first. The words are read as in mail search
    /// (``SearchQuery``): the last one may be unfinished, and quotes make a phrase.
    public func searchCalendarObjects(
        _ text: String, loginId: Int64? = nil, limit: Int = 50
    ) async throws -> [CalendarObjectRecord] {
        guard let match = FTS5MatchExpression.build(from: text) else { return [] }
        return try await dbQueue.read { db in
            try CalendarObjectRecord.fetchAll(
                db,
                sql: """
                    SELECT o.* FROM calendarSearch
                      JOIN calendarObject o ON o.id = calendarSearch.rowid
                     WHERE calendarSearch MATCH :match AND +o.calendarId IN (\(Self.shownCalendars))
                     ORDER BY bm25(calendarSearch, 10.0, 4.0, 1.0, 6.0), o.firstStart DESC
                     LIMIT :limit
                    """,
                arguments: ["match": match, "loginId": loginId, "limit": limit]
            )
        }
    }

    /// The objects of shown calendars that ``CalendarSearchTerms`` match in the title, location,
    /// description or people, whatever their date, live. In no useful order: which comes first
    /// depends on the next occurrence, and the store does not know those.
    ///
    /// It reads the text of every shown object. That is 45 ms for 10,000 of them
    /// (`CalendarPerformanceTests`).
    public func observeCalendarObjects(
        matching terms: CalendarSearchTerms, limit: Int = 500
    ) -> StoreObservation<[CalendarObjectRecord]> {
        observation { db in try Self.fetchObjects(db, matching: terms, limit: limit) }
    }

    static func fetchObjects(
        _ db: Database, matching terms: CalendarSearchTerms, limit: Int
    ) throws -> [CalendarObjectRecord] {
        let rows = try Row.fetchCursor(
            db,
            sql: """
                SELECT o.id, s.title, s.location, s.description, s.people
                  FROM calendarObject o JOIN calendarSearch s ON s.rowid = o.id
                 WHERE o.calendarId IN (\(shownCalendars))
                """, arguments: ["loginId": nil])
        var ids: [Int64] = []
        while ids.count < limit, let row = try rows.next() {
            if terms.matches((1...4).lazy.map { row[$0] as String? }) { ids.append(row[0]) }
        }
        let list = try String(decoding: JSONEncoder().encode(ids), as: UTF8.self)
        return try CalendarObjectRecord.fetchAll(
            db, sql: "SELECT * FROM calendarObject WHERE id IN (SELECT value FROM json_each(?)) ORDER BY id",
            arguments: [list])
    }

    /// The tasks of shown calendars that have no date and are not completed, live: what waits to be
    /// put into the calendar. Cancelled ones are among them, as on the web.
    ///
    /// Completed means the status here. A task that only says 100 % is the caller's to leave out.
    public func observeUnscheduledTasks() -> StoreObservation<[CalendarObjectRecord]> {
        observation { db in
            try CalendarObjectRecord.fetchAll(db, sql: Self.unscheduledSQL, arguments: ["loginId": nil])
        }
    }

    /// Both columns, because only `lastEnd` would also be true of every endless series.
    static let unscheduledSQL = """
        SELECT * FROM calendarObject
         WHERE lastEnd IS NULL AND firstStart IS NULL AND component = 'VTODO'
           AND (status IS NULL OR status <> 'COMPLETED') AND +calendarId IN (\(shownCalendars))
         ORDER BY summary COLLATE NOCASE, id
        """

    /// The mirrored messages that carry an invitation, answer or cancellation for one event,
    /// in every mail account of the login, oldest first, live (ADR-0180).
    public func observeMessages(invitationUID: String, loginId: Int64) -> StoreObservation<[MessageRecord]> {
        observation { db in
            try MessageRecord.fetchAll(
                db,
                sql: """
                    SELECT m.* FROM message m
                      JOIN account a ON a.id = m.accountId
                      JOIN login l ON l.serverURL = a.serverURL AND l.loginName = a.loginName
                     WHERE m.invitationUID = ? AND l.id = ?
                     ORDER BY m.sentAt, m.id
                    """,
                arguments: [invitationUID, loginId]
            )
        }
    }

    /// ``observeMessages(invitationUID:loginId:)`` with what each message says about the event, for
    /// the versions of an invitation and the answers to it.
    public func observeInvitationMessages(
        uid: String, loginId: Int64
    ) -> StoreObservation<[InvitationMessageRecord]> {
        observation { db in
            try InvitationMessageRecord.fetchAll(
                db,
                sql: """
                    SELECT m.id, m.messageId, m.mailboxId, m.subject, m.fromEmail, m.fromLabel, m.sentAt,
                           b.schedulingJSON
                      FROM message m
                      JOIN account a ON a.id = m.accountId
                      JOIN login l ON l.serverURL = a.serverURL AND l.loginName = a.loginName
                      LEFT JOIN messageBody b ON b.messageId = m.id
                     WHERE m.invitationUID = ? AND l.id = ?
                     ORDER BY m.sentAt, m.id
                    """,
                arguments: [uid, loginId]
            )
        }
    }
}
