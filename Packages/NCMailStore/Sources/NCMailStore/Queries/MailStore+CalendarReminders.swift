// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import GRDB

/// An object that may ring, with the login whose calendar it is in.
public struct CalendarReminderCandidate: Sendable, Equatable {
    public var object: CalendarObjectRecord
    public var loginId: Int64

    public init(object: CalendarObjectRecord, loginId: Int64) {
        self.object = object
        self.loginId = loginId
    }
}

extension MailStore {
    /// The objects with an alarm whose first to last occurrence overlaps `range`, live, in the
    /// calendars that ring for the login.
    ///
    /// Which calendars those are is the server's own rule
    /// ([ADR-0220](../../../../../docs/decisions/0220-reminders-ring-for-whom-the-server-rings.md)):
    /// not a muted one, a subscription, a delegator's, or a shared one the login cannot edit. A
    /// hidden calendar rings, which is why this is not
    /// ``observeCalendarObjects(overlapping:loginId:)``.
    ///
    /// It fires for a changed object and for a calendar that is muted, removed or shared anew.
    public func observeCalendarReminderCandidates(
        overlapping range: Range<Int64>
    ) -> StoreObservation<[CalendarReminderCandidate]> {
        observation { db in
            let rows = try Row.fetchAll(
                db, sql: Self.reminderSQL, arguments: ["from": range.lowerBound, "to": range.upperBound])
            return try rows.map {
                CalendarReminderCandidate(object: try CalendarObjectRecord(row: $0), loginId: $0["loginId"])
            }
        }
    }

    /// The newest mirrored message that carries an event's invitation, in any mail account of the
    /// login.
    public func latestMessage(invitationUID: String, loginId: Int64) async throws -> MessageRecord? {
        try await dbQueue.read { db in
            try MessageRecord.fetchOne(
                db,
                sql: """
                    SELECT m.* FROM message m
                      JOIN account a ON a.id = m.accountId
                      JOIN login l ON l.serverURL = a.serverURL AND l.loginName = a.loginName
                     WHERE m.invitationUID = ? AND l.id = ?
                     ORDER BY m.sentAt DESC, m.id DESC LIMIT 1
                    """,
                arguments: [invitationUID, loginId])
        }
    }

    /// `ics` is read only for the rows the index left over. A line that starts an alarm is short
    /// enough that no client folds it.
    private static let reminderSQL = """
        SELECT o.*, c.loginId AS loginId FROM calendarObject o JOIN calendar c ON c.id = o.calendarId
         WHERE (o.lastEnd >= :from OR o.lastEnd IS NULL) AND o.firstStart < :to
           AND NOT c.isMuted AND NOT c.isRemoved AND c.delegatorURL IS NULL AND c.sourceURL IS NULL
           AND (c.sharedBy IS NULL OR c.isWritable)
           AND o.ics LIKE '%BEGIN:VALARM%'
         ORDER BY o.firstStart, o.id
        """
}
