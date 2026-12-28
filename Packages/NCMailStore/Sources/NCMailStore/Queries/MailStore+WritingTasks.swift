// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import GRDB

// MARK: - AI writing tasks (ADR-0255)

extension MailStore {
    @discardableResult
    public func insert(writingTask: WritingTaskRecord) async throws -> WritingTaskRecord {
        try await dbQueue.write { db in
            var row = writingTask
            row.id = nil
            try row.insert(db)
            return row
        }
    }

    public func writingTask(id: Int64) async throws -> WritingTaskRecord? {
        try await dbQueue.read { db in try WritingTaskRecord.fetchOne(db, key: id) }
    }

    /// The task a reopened composer picks up again.
    public func openWritingTask(draftId: Int64) async throws -> WritingTaskRecord? {
        try await dbQueue.read { db in
            try WritingTaskRecord.fetchOne(
                db,
                sql: "SELECT * FROM writingTask WHERE draftId = ? AND state != 'dismissed' ORDER BY id DESC",
                arguments: [draftId]
            )
        }
    }

    public func writingTasks(loginId: Int64) async throws -> [WritingTaskRecord] {
        try await dbQueue.read { db in
            try WritingTaskRecord.fetchAll(
                db, sql: "SELECT * FROM writingTask WHERE loginId = ? ORDER BY id", arguments: [loginId])
        }
    }

    public func observeWritingTask(id: Int64) -> StoreObservation<WritingTaskRecord?> {
        observation { db in try WritingTaskRecord.fetchOne(db, key: id) }
    }

    /// Records what the server holds. Applies in every state: a task dismissed while it was
    /// being scheduled still has to be deleted there.
    public func setWritingTaskRemote(
        id: Int64, _ remoteState: WritingTaskRecord.RemoteState, remoteId: Int? = nil
    ) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "UPDATE writingTask SET remoteState = ?, remoteId = ? WHERE id = ?",
                arguments: [remoteState.rawValue, remoteId, id])
        }
    }

    /// Stores the result of a pending task. A task the user dismissed meanwhile stays empty.
    public func completeWritingTask(id: Int64, output: String) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "UPDATE writingTask SET state = 'ready', output = ? WHERE id = ? AND state = 'pending'",
                arguments: [output, id])
        }
    }

    public func failWritingTask(id: Int64, error: String, message: String? = nil) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: """
                    UPDATE writingTask SET state = 'failed', error = ?, errorMessage = ?
                    WHERE id = ? AND state = 'pending'
                    """,
                arguments: [error, message, id])
        }
    }

    /// Empties a task the user is done with. The row stays until ``deleteWritingTask(id:)``.
    public func dismissWritingTask(id: Int64) async throws {
        try await dbQueue.write { db in try Self.dismissWritingTasks(db, where: "id = ?", [id]) }
    }

    /// Dismisses the tasks whose draft was sent, closed or discarded without the composer
    /// doing it, such as by a crash.
    public func dismissOrphanedWritingTasks(loginId: Int64) async throws {
        try await dbQueue.write { db in
            try Self.dismissWritingTasks(db, where: "loginId = ? AND draftId IS NULL", [loginId])
        }
    }

    public func deleteWritingTask(id: Int64) async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM writingTask WHERE id = ?", arguments: [id])
        }
    }

    private static func dismissWritingTasks(
        _ db: Database, where condition: String, _ arguments: StatementArguments
    ) throws {
        try db.execute(
            sql: """
                UPDATE writingTask
                SET state = 'dismissed', inputJSON = '{}', sourceText = '', output = NULL, errorMessage = NULL
                WHERE \(condition)
                """,
            arguments: arguments)
    }
}
