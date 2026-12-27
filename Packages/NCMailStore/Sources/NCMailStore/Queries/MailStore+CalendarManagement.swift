// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import GRDB

extension MailStore {
    /// Whom a calendar is shared with and its public link, as the server just listed them. Only these
    /// two: the rest of the row may have an edit in it that the server does not know yet.
    public func setCalendarSharing(sharesJSON: String, publishURL: String?, calendarId: Int64) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: """
                    UPDATE calendar SET sharesJSON = :shares, publishURL = :link
                     WHERE id = :id AND (sharesJSON <> :shares OR publishURL IS NOT :link)
                    """,
                arguments: ["shares": sharesJSON, "link": publishURL, "id": calendarId])
        }
    }

    /// One calendar, live. Nil once it is gone, or deleted here.
    public func observeCalendar(id: Int64) -> StoreObservation<CalendarRecord?> {
        observation { db in
            try CalendarRecord.fetchOne(
                db, sql: "SELECT * FROM calendar WHERE id = ? AND NOT isRemoved", arguments: [id])
        }
    }

    /// Everything in one calendar, shown or hidden, by start: what an export writes.
    public func calendarObjects(calendarId: Int64) async throws -> [CalendarObjectRecord] {
        try await dbQueue.read { db in
            try CalendarObjectRecord.fetchAll(
                db, sql: "SELECT * FROM calendarObject WHERE calendarId = ? ORDER BY firstStart, id",
                arguments: [calendarId])
        }
    }

    public func calendarObjectCount(calendarId: Int64) async throws -> Int {
        try await dbQueue.read { db in
            try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM calendarObject WHERE calendarId = ?", arguments: [calendarId]) ?? 0
        }
    }
}
