// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import GRDB
import Testing

@testable import NCMailStore

/// The `calendarObjects` migration over a mirror that has been in use.
@Suite("Calendar migration")
struct CalendarMigrationTests {
    /// Two accounts of one login, one of a login that has no row yet, and `body` on top.
    private static func migrated(_ body: @escaping @Sendable (Database) throws -> Void) async throws -> DatabaseQueue {
        let queue = try DatabaseQueue()
        try MailStoreMigrations.migrator.migrate(queue, upTo: "purgeRemovedSearchPostings")
        try await queue.write { db in
            for (id, login) in [(1, "ada"), (2, "ada"), (3, "grace")] {
                try db.execute(
                    sql: """
                        INSERT INTO account (id, serverURL, loginName, remoteId, name, emailAddress, rawJSON)
                        VALUES (?, 'https://one.example.invalid/', ?, ?, 'Test', 't@example.invalid', '{}')
                        """,
                    arguments: [id, login, id]
                )
            }
            try db.execute(
                sql: "INSERT INTO login (id, serverURL, loginName) VALUES (7, 'https://one.example.invalid/', 'ada')")
            try body(db)
        }
        try MailStoreMigrations.migrator.migrate(queue)
        return queue
    }

    /// Stands for the login the migration creates, whose id is SQLite's to choose.
    private static let madeLogin: Int64 = -1

    private struct Queued {
        var id: Int64
        var kind: String
        var accountId: Int64
        var payload = "{}"
        var state = "pending"
        var attempts = 0
        var nextAttemptAt: Int64?
        var lastError: String?
        /// Who has to own the row afterwards.
        var expectedLogin: Int64?
    }

    @Test func queuedRowsOfBothKindsKeepTheirOrderAndState() async throws {
        let dav = #"{"dav":{"loginId":7},"erases":false}"#
        let rows = [
            Queued(id: 3, kind: "setFlags", accountId: 1, payload: #"{"flags":{"seen":true}}"#),
            Queued(id: 4, kind: "contactPut", accountId: 1, payload: dav, expectedLogin: 7),
            Queued(
                id: 5, kind: "move", accountId: 2, state: "failed", attempts: 6, nextAttemptAt: 900,
                lastError: "server 500"),
            Queued(
                id: 6, kind: "calendarPut", accountId: 1, payload: dav, attempts: 5, nextAttemptAt: 315_360_000,
                lastError: "conflict", expectedLogin: 7),
            Queued(id: 7, kind: "createTag", accountId: 1, attempts: 5, lastError: "conflict"),
            Queued(
                id: 8, kind: "contactDelete", accountId: 1, payload: dav, state: "failed", attempts: 9,
                nextAttemptAt: 901, lastError: "server 500", expectedLogin: 7),
            Queued(id: 9, kind: "addressBookShare", accountId: 1, payload: dav, state: "inFlight", expectedLogin: 7),
            // No login to be read from the payload, or one that is gone: the account's own.
            Queued(id: 10, kind: "contactFavorite", accountId: 2, payload: "not json", expectedLogin: 7),
            Queued(id: 11, kind: "calendarPut", accountId: 2, payload: #"{"dav":{"loginId":99}}"#, expectedLogin: 7),
            // The account's login has no row, so the migration makes one.
            Queued(id: 12, kind: "contactPut", accountId: 3, payload: "{}", expectedLogin: Self.madeLogin),
            // A preference is the login's too, but it is a mail request: it stays (ADR-0149).
            Queued(id: 13, kind: "setPreference", accountId: 1, payload: #"{"intent":{"loginId":7}}"#),
        ]
        let queue = try await Self.migrated { db in
            for row in rows {
                try db.execute(
                    sql: """
                        INSERT INTO pendingOperation
                            (id, kind, accountId, messageId, threadRootId, mailboxId, payloadJSON, createdAt,
                             baseSyncedAt, state, attempts, nextAttemptAt, lastError)
                        VALUES (?, ?, ?, 21, 'root', 22, ?, 23, 24, ?, ?, ?, ?)
                        """,
                    arguments: [
                        row.id, row.kind, row.accountId, row.payload, row.state, row.attempts, row.nextAttemptAt,
                        row.lastError,
                    ]
                )
            }
            // The newest id ever handed out belongs to a row that has been sent since.
            try db.execute(
                sql: """
                    INSERT INTO pendingOperation (id, kind, accountId, payloadJSON, createdAt, baseSyncedAt)
                        VALUES (40, 'move', 1, '{}', 1, 1);
                    DELETE FROM pendingOperation WHERE id = 40;
                    """)
        }

        let made = try #require(
            try await queue.read { db in try Int64.fetchOne(db, sql: "SELECT id FROM login WHERE loginName = 'grace'") }
        )
        let after = try await queue.read { db in
            try PendingOperationRecord.fetchAll(db, sql: "SELECT * FROM pendingOperation ORDER BY id")
        }
        let expected = rows.map { row in
            PendingOperationRecord(
                id: row.id, kind: row.kind, accountId: row.expectedLogin == nil ? row.accountId : nil,
                loginId: row.expectedLogin == Self.madeLogin ? made : row.expectedLogin, messageId: 21,
                threadRootId: "root", mailboxId: 22,
                payloadJSON: row.payload, createdAt: 23, baseSyncedAt: 24,
                state: PendingOperationState(rawValue: row.state) ?? .pending, attempts: row.attempts,
                nextAttemptAt: row.nextAttemptAt, lastError: row.lastError)
        }
        #expect(after == expected)

        let next = try await queue.write { db -> Int64? in
            var row = PendingOperationRecord(
                kind: "move", accountId: 1, payloadJSON: "{}", createdAt: 1, baseSyncedAt: 1)
            try row.insert(db)
            return row.id
        }
        #expect(next == 41)
    }

    @Test func aRowHasExactlyOneOwner() async throws {
        let queue = try await Self.migrated { _ in }
        for (accountId, loginId) in [(nil, nil), (1, 7)] as [(Int64?, Int64?)] {
            await #expect(throws: DatabaseError.self) {
                try await queue.write { db in
                    var row = PendingOperationRecord(
                        kind: "move", accountId: accountId, loginId: loginId, payloadJSON: "{}", createdAt: 1,
                        baseSyncedAt: 1)
                    try row.insert(db)
                }
            }
        }
    }

    @Test func calendarsKeepTheirRowsAndIds() async throws {
        let queue = try await Self.migrated { db in
            try db.execute(
                sql: """
                    INSERT INTO calendar (id, loginId, url, displayName, color, position, fetchedAt, isDefaultSchedule)
                    VALUES (5, 7, '/cal/personal/', 'Personal', '#00679e', 2, 11, 1),
                           (9, 7, '/cal/work/', 'Work', NULL, 1, 11, 0)
                    """)
        }
        let calendars = try await queue.read { db in
            try CalendarRecord.fetchAll(db, sql: "SELECT * FROM calendar ORDER BY id")
        }
        #expect(
            calendars == [
                CalendarRecord(
                    id: 5, loginId: 7, url: "/cal/personal/", displayName: "Personal", color: "#00679e",
                    isDefaultSchedule: true, position: 2, fetchedAt: 11),
                CalendarRecord(id: 9, loginId: 7, url: "/cal/work/", displayName: "Work", position: 1, fetchedAt: 11),
            ])
    }

    @Test func mirroredBodiesGetTheirInvitationUID() async throws {
        let scheduling = try RecordedInvitation.schedulingJSON()
        let queue = try await Self.migrated { db in
            try db.execute(
                sql: """
                    INSERT INTO mailbox (id, accountId, remoteId, name, displayName, rawJSON)
                    VALUES (1, 1, 1, 'INBOX', 'INBOX', '{}')
                    """)
            for (id, json) in [(1, scheduling), (2, "[]"), (3, nil), (4, "not json")] as [(Int64, String?)] {
                try db.execute(
                    sql: """
                        INSERT INTO message (id, remoteId, mailboxId, accountId, sentAt, syncedAt, rawJSON)
                        VALUES (?, ?, 1, 1, 1, 1, '{}')
                        """, arguments: [id, id])
                try db.execute(
                    sql:
                        "INSERT INTO messageBody (messageId, schedulingJSON, fetchedAt, rawJSON) VALUES (?, ?, 1, '{}')",
                    arguments: [id, json])
            }
        }
        let uids = try await queue.read { db in
            try String?.fetchAll(db, sql: "SELECT invitationUID FROM message ORDER BY id")
        }
        #expect(uids == [RecordedInvitation.uid, nil, nil, nil])
    }
}

/// The invitation WS-34 recorded from the dev server, as `messageBody.schedulingJSON` holds it.
enum RecordedInvitation {
    static let uid = "ws34-imip-1791118152"

    static func schedulingJSON() throws -> String {
        let body = try JSONSerialization.jsonObject(
            with: Data(try RecordedFixture.load("message-body-imip-ws34.json").utf8))
        let scheduling = try #require((body as? [String: Any])?["scheduling"])
        return String(decoding: try JSONSerialization.data(withJSONObject: scheduling), as: UTF8.self)
    }
}
