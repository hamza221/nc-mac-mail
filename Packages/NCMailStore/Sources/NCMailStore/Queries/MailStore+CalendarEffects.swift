// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import GRDB

/// One change a queued calendar write makes to the mirror or to the queue itself, in the
/// transaction that queues, settles or discards it.
///
/// A calendar that has gone from the mirror takes its objects with it, so an effect that names
/// one does nothing rather than failing the queue's transaction.
public enum CalendarEffect: Sendable, Equatable {
    case upsertObject(CalendarObjectWrite, calendarId: Int64)
    /// The server's answer to a write, unless the user has changed the object again since:
    /// applied only while the mirror still holds the `sent` text.
    case settleObject(CalendarObjectWrite, calendarId: Int64, sent: String)
    case deleteObject(calendarId: Int64, href: String)
    /// Keeps the row's id, attendees and search row.
    case moveObject(fromCalendarId: Int64, fromHref: String, toCalendarId: Int64, toHref: String)
    /// ``MailStore/upsert(calendar:)``.
    case upsertCalendar(CalendarRecord)
    /// Hides a calendar and everything in it, or brings it back.
    case setCalendarRemoved(calendarId: Int64, Bool)
    /// Removes a calendar with everything in it.
    case deleteCalendar(calendarId: Int64)
    /// Where invitations to the login go. Nil: none of its calendars.
    case setDefaultCalendar(loginId: Int64, calendarId: Int64?)
    /// Queues another write, for one that has to follow from the outcome of this one.
    case insertOperation(PendingOperationRecord)
    /// Replaces what a waiting row will send. `unpark` also clears its wait and its error, and
    /// leaves one attempt: the row has been tried, which folding has to know.
    case rewriteOperation(id: Int64, kind: String, payloadJSON: String, unpark: Bool)
}

extension MailStore {
    static func apply(_ effect: CalendarEffect, in db: Database) throws {
        switch effect {
        case .upsertObject(let object, let calendarId):
            guard try exists(calendarId, in: db) else { return }
            _ = try write([object], calendarId: calendarId, in: db)
        case .settleObject(let object, let calendarId, let sent):
            let current = try String.fetchOne(
                db,
                sql: "SELECT ics FROM calendarObject WHERE calendarId = ? AND href = ?",
                arguments: [calendarId, object.href])
            guard current == sent else { return }
            _ = try write([object], calendarId: calendarId, in: db)
        case .deleteObject(let calendarId, let href):
            try db.execute(
                sql: "DELETE FROM calendarObject WHERE calendarId = ? AND href = ?", arguments: [calendarId, href])
        case .moveObject(let fromCalendarId, let fromHref, let toCalendarId, let toHref):
            guard try exists(toCalendarId, in: db) else { return }
            try db.execute(
                sql: "UPDATE calendarObject SET calendarId = ?, href = ? WHERE calendarId = ? AND href = ?",
                arguments: [toCalendarId, toHref, fromCalendarId, fromHref])
        case .upsertCalendar(let calendar):
            _ = try merge(calendar, in: db)
        case .setCalendarRemoved(let calendarId, let isRemoved):
            try db.execute(sql: "UPDATE calendar SET isRemoved = ? WHERE id = ?", arguments: [isRemoved, calendarId])
        case .deleteCalendar(let calendarId):
            try db.execute(sql: "DELETE FROM calendar WHERE id = ?", arguments: [calendarId])
        case .setDefaultCalendar(let loginId, let calendarId):
            try db.execute(
                sql: """
                    UPDATE calendar SET isDefaultSchedule = id IS ?
                     WHERE loginId = ? AND isDefaultSchedule <> (id IS ?)
                    """,
                arguments: [calendarId, loginId, calendarId])
        case .insertOperation(let operation):
            var row = operation
            try row.insert(db)
        case .rewriteOperation(let id, let kind, let payloadJSON, let unpark):
            try db.execute(
                sql: "UPDATE pendingOperation SET kind = ?, payloadJSON = ? WHERE id = ?",
                arguments: [kind, payloadJSON, id])
            guard unpark else { return }
            try db.execute(
                sql: """
                    UPDATE pendingOperation
                       SET state = 'pending', attempts = 1, nextAttemptAt = NULL, lastError = NULL
                     WHERE id = ?
                    """,
                arguments: [id])
        }
    }

    private static func exists(_ calendarId: Int64, in db: Database) throws -> Bool {
        try Bool.fetchOne(
            db, sql: "SELECT EXISTS (SELECT 1 FROM calendar WHERE id = ?)", arguments: [calendarId]) ?? false
    }
}
