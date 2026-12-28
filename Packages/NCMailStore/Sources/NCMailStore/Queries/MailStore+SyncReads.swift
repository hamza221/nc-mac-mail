// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import GRDB

/// The narrow reads the sync engine makes on every pass.
extension MailStore {
    /// One mailbox's messages dated within `sentAt`, newest first: the `limit` newest, or
    /// every one of them.
    public func mirroredMessages(
        mailboxId: Int64,
        sentAt: ClosedRange<Int64> = .min ... .max,
        limit: Int? = nil
    ) async throws -> [MirroredMessage] {
        try await dbQueue.read { db in
            try MirroredMessage.fetchAll(
                db,
                sql: """
                    SELECT id, remoteId, sentAt, bodyState FROM message
                     WHERE mailboxId = ? AND sentAt BETWEEN ? AND ?
                     ORDER BY sentAt DESC
                     LIMIT ?
                    """,
                // SQLite reads a negative limit as none.
                arguments: [mailboxId, sentAt.lowerBound, sentAt.upperBound, limit ?? -1]
            )
        }
    }

    /// The local id of each of `remoteIds` that is stored in this mailbox.
    public func localIds(remoteIds: [Int64], mailboxId: Int64, accountId: Int64) async throws -> [Int64: Int64] {
        guard !remoteIds.isEmpty else { return [:] }
        // `+mailboxId` keeps that term off an index, so the plan is always one seek of
        // `idxMessageAccountRemote` per id and never a walk of the mailbox.
        let sql = """
            SELECT remoteId, id FROM message
             WHERE accountId = ? AND remoteId IN \(databaseQuestionMarks(count: remoteIds.count))
               AND +mailboxId = ?
            """
        return try await dbQueue.read { db in
            let rows = try Row.fetchAll(
                db, sql: sql, arguments: StatementArguments([accountId] + remoteIds + [mailboxId])
            )
            return Dictionary(
                rows.map { row -> (Int64, Int64) in (row["remoteId"], row["id"]) },
                uniquingKeysWith: { first, _ in first }
            )
        }
    }

    /// How many messages of one mailbox are stored, and how many of them are unread, for
    /// comparing with the server's own two figures. Answered from `idxMessageMailboxSeen`
    /// alone, unlike ``mailboxCounts(mailboxId:)``, which has to visit every row.
    public func storedCounts(mailboxId: Int64) async throws -> (total: Int, unread: Int) {
        try await dbQueue.read { db in
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT count(*) AS total, coalesce(sum(isSeen = 0), 0) AS unread
                      FROM message WHERE mailboxId = ?
                    """,
                arguments: [mailboxId]
            )
            return (total: row?["total"] ?? 0, unread: row?["unread"] ?? 0)
        }
    }
}
