// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import GRDB
import Testing

@testable import NCMailStore

@Suite("Migrations")
struct MigrationTests {
    /// The contract. If this fails, either `schema.sql` or `Migrations.swift` was changed
    /// without the other, and the failure names the object that diverged.
    @Test func schemaMatchesReference() async throws {
        let migrated = try await SchemaDump.ofDatabase(MailStore.inMemory())
        let reference = SchemaDump.ofSQL(try ReferenceSchema.load())

        #expect(Set(migrated.keys) == Set(reference.keys))
        for name in Set(migrated.keys).intersection(reference.keys).sorted() {
            #expect(migrated[name] == reference[name], "\(name) differs from docs/reference/schema.sql")
        }
    }

    /// The reference has to be worth comparing against. A normaliser that flattened everything
    /// to the empty string would pass the test above without noticing.
    @Test func referenceSchemaIsNotEmpty() throws {
        let reference = SchemaDump.ofSQL(try ReferenceSchema.load())
        #expect(reference.count == 77)
        #expect(reference["message"]?.contains("bodyState TEXT NOT NULL DEFAULT 'missing'") == true)
        #expect(reference["login"]?.contains("UNIQUE (serverURL, loginName)") == true)
        #expect(reference["draft"]?.contains("sendRequestedAt INTEGER") == true)
    }

    @Test func migratingAnAlreadyMigratedDatabaseChangesNothing() async throws {
        let store = try MailStore.inMemory()
        let before = try await SchemaDump.ofDatabase(store)
        try MailStoreMigrations.migrator.migrate(store.dbQueue)
        let after = try await SchemaDump.ofDatabase(store)
        #expect(before == after)
    }

    /// The upgrade path a shipped v1 mirror takes: stop at v1, live for a while, then apply
    /// v2. The identities already mirrored must each have a `login` row afterwards — the
    /// backfill ADR-0079 promises — deduplicated across accounts of the same login.
    @Test func upgradingAV1MirrorBackfillsItsLogins() async throws {
        let queue = try DatabaseQueue()
        try MailStoreMigrations.migrator.migrate(queue, upTo: "v1")
        try await queue.write { db in
            for (remoteId, login) in [(1, "ada"), (2, "ada"), (1, "grace")] {
                try db.execute(
                    sql: """
                        INSERT INTO account (serverURL, loginName, remoteId, name, emailAddress, rawJSON)
                        VALUES ('https://one.example.invalid/', ?, ?, 'Test', 't@example.invalid', '{}')
                        """,
                    arguments: [login, remoteId]
                )
            }
        }

        try MailStoreMigrations.migrator.migrate(queue)

        let logins = try await queue.read { db in
            try String.fetchAll(db, sql: "SELECT loginName FROM login ORDER BY loginName")
        }
        #expect(logins == ["ada", "grace"])
        // And the accounts kept their rows, new columns at their defaults.
        let modes = try await queue.read { db in
            try String?.fetchAll(db, sql: "SELECT editorMode FROM account")
        }
        #expect(modes == [nil, nil, nil])
    }

    /// v1 → v2 → v3 → v4, one step at a time: a draft written under v2 survives v3 with no
    /// send intent recorded, and an address book and calendar written under v3 survive v4.
    @Test func upgradingStepByStepAddsTheDraftSendColumns() async throws {
        let queue = try DatabaseQueue()
        try MailStoreMigrations.migrator.migrate(queue, upTo: "v1")
        try MailStoreMigrations.migrator.migrate(queue, upTo: "v2")
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO account (serverURL, loginName, remoteId, name, emailAddress, rawJSON)
                    VALUES ('https://one.example.invalid/', 'ada', 1, 'Test', 't@example.invalid', '{}');
                    INSERT INTO draft (accountId, subject, createdAt, updatedAt) VALUES (1, 'kept', 1, 1);
                    """
            )
        }

        try MailStoreMigrations.migrator.migrate(queue, upTo: "v3")
        try await queue.write { db in
            try db.execute(
                // v2 backfills logins only from pre-v2 accounts, so this one is written by hand.
                sql: """
                    INSERT INTO login (serverURL, loginName) VALUES ('https://one.example.invalid/', 'ada');
                    INSERT INTO addressBook (loginId, url, displayName, isEnabled) VALUES (1, 'https://one.example.invalid/ab/', 'Book', 0);
                    INSERT INTO calendar (loginId, url, displayName, fetchedAt) VALUES (1, 'https://one.example.invalid/cal/', 'Cal', 7);
                    """
            )
        }

        try MailStoreMigrations.migrator.migrate(queue, upTo: "v4")

        let applied = try await queue.read { db in try MailStoreMigrations.migrator.appliedMigrations(db) }
        #expect(applied == ["v1", "v2", "v3", "v4"])
        // Not through the records: they have columns a later migration adds.
        let book = try await queue.read { db in
            try String.fetchOne(
                db, sql: "SELECT displayName || isEnabled || coalesce(sharedBy, 'own') FROM addressBook")
        }
        #expect(book == "Book0own")
        let calendar = try await queue.read { db in
            try String.fetchOne(
                db, sql: "SELECT displayName || fetchedAt || isDefaultSchedule FROM calendar")
        }
        #expect(calendar == "Cal70")
        let draft = try await queue.read { db in
            try DraftRecord.fetchOne(db, sql: "SELECT * FROM draft")
        }
        #expect(draft?.subject == "kept")
        #expect(draft?.sendState == nil)
        #expect(draft?.sendRequestedAt == nil)
        #expect(draft?.replacesMessageId == nil)
    }

    /// An account mirrored before v5 keeps having its sent messages copied: the server it
    /// came from either predates the setting or had it on, which is the setting's default.
    @Test func upgradingAV4MirrorKeepsSavingSentCopies() async throws {
        let queue = try DatabaseQueue()
        try MailStoreMigrations.migrator.migrate(queue, upTo: "purgeRemovedSearchPostings")
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO account (serverURL, loginName, remoteId, name, emailAddress, rawJSON)
                    VALUES ('https://one.example.invalid/', 'ada', 1, 'Test', 't@example.invalid', '{}')
                    """
            )
        }

        try MailStoreMigrations.migrator.migrate(queue)

        let applied = try await queue.read { db in try MailStoreMigrations.migrator.appliedMigrations(db) }
        #expect(
            applied.suffix(8) == [
                "v5", "v6", "draftSignatureAndQuote", "calendarObjects", "calendarRemoval", "contactsParity",
                "addressBookShares", "addressBookDescription",
            ])
        #expect(applied.last == MailStoreMigrations.currentVersion)
        let account = try await queue.read { db in try AccountRecord.fetchOne(db) }
        #expect(account?.saveSentCopy == true)
    }

    /// A change queued offline by an older build is still sent after the upgrade: the account
    /// it stored has to decode with the columns added since.
    @Test func upgradingKeepsQueuedAccountSnapshotsDecodable() async throws {
        let queue = try DatabaseQueue()
        try MailStoreMigrations.migrator.migrate(queue, upTo: "purgeRemovedSearchPostings")
        let current = AccountRecord(
            id: 1, identity: ServerIdentity(serverURL: "https://one.example.invalid/", loginName: "ada"),
            remoteId: 1, name: "Test", emailAddress: "t@example.invalid", rawJSON: "{}")
        var old = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(current)) as? [String: Any])
        for added in ["saveSentCopy", "mailProtocol"] { old[added] = nil }
        let snapshot = try JSONSerialization.data(withJSONObject: ["before": ["rows": ["account": old]]])
        let payloads = [String(decoding: snapshot, as: UTF8.self), #"{"before":{"flags":{}}}"#]
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO account (serverURL, loginName, remoteId, name, emailAddress, rawJSON)
                    VALUES ('https://one.example.invalid/', 'ada', 1, 'Test', 't@example.invalid', '{}')
                    """
            )
            for payload in payloads {
                try db.execute(
                    sql: """
                        INSERT INTO pendingOperation (kind, accountId, payloadJSON, createdAt, baseSyncedAt)
                        VALUES ('setSignature', 1, ?, 0, 0)
                        """, arguments: [payload])
            }
        }

        try MailStoreMigrations.migrator.migrate(queue)

        let migrated = try await queue.read { db in
            try String.fetchAll(
                db, sql: "SELECT coalesce(payloadJSON -> '$.before.rows.account', payloadJSON) FROM pendingOperation")
        }
        #expect(try JSONDecoder().decode(AccountRecord.self, from: Data(migrated[0].utf8)) == current)
        #expect(migrated[1] == payloads[1])
    }

    /// → v6: an account mirrored before the protocol column existed reads as IMAP, which
    /// is all the server it came from could have been.
    @Test func upgradingToV6ReadsExistingAccountsAsIMAP() async throws {
        let queue = try DatabaseQueue()
        try MailStoreMigrations.migrator.migrate(queue, upTo: "v4")
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO account (serverURL, loginName, remoteId, name, emailAddress, rawJSON)
                    VALUES ('https://one.example.invalid/', 'ada', 1, 'Test', 't@example.invalid', '{}');
                    """
            )
        }

        try MailStoreMigrations.migrator.migrate(queue)

        let account = try await queue.read { db in try AccountRecord.fetchOne(db, sql: "SELECT * FROM account") }
        #expect(account?.name == "Test")
        #expect(account?.mailProtocol == .imap)
    }

    /// A draft the first release saved keeps its composed body, and says it is one: every new
    /// column is NULL.
    @Test func upgradingAReleasedMirrorKeepsItsDrafts() async throws {
        let queue = try DatabaseQueue()
        try MailStoreMigrations.migrator.migrate(queue, upTo: "purgeRemovedSearchPostings")
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO account (serverURL, loginName, remoteId, name, emailAddress, rawJSON)
                    VALUES ('https://one.example.invalid/', 'ada', 1, 'Test', 't@example.invalid', '{}');
                    INSERT INTO draft (accountId, subject, editorBody, createdAt, updatedAt)
                    VALUES (1, 'kept', '<p>whole body</p>', 1, 1);
                    """
            )
        }

        try MailStoreMigrations.migrator.migrate(queue)

        let old = try #require(try await queue.read { db in try DraftRecord.fetchOne(db) })
        #expect(old.subject == "kept")
        #expect(old.editorBody == "<p>whole body</p>")
        #expect(old.signature == nil && old.quoteHtml == nil && old.quotePlain == nil)
        #expect(old.signatureFollowsFrom == nil)
        #expect(old.signatureAboveQuote == nil && old.replyBelowQuote == nil)
    }

    @Test func foreignKeysAreEnforced() async throws {
        let store = try MailStore.inMemory()
        await #expect(throws: DatabaseError.self) {
            try await store.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO mailbox (accountId, remoteId, name, displayName, rawJSON)
                        VALUES (999, 1, 'INBOX', 'INBOX', '{}')
                        """
                )
            }
        }
    }

    @Test func aFileBackedMirrorUsesWriteAheadLogging() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ncmailstore-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = try MailStore(url: directory.appending(path: "mirror.sqlite"))
        let mode = try await store.read { db in try String.fetchOne(db, sql: "PRAGMA journal_mode") }
        #expect(mode == "wal")
        #expect(store.fileSizeOnDisk() > 0)
    }

    /// SQLite does not call `sqlite3_update_hook` for a WITHOUT ROWID table, and GRDB's
    /// `ValueObservation` is built on that hook, so an observation of such a table never fires —
    /// it just waits. Anything a view might watch has to have a rowid. `messageAddress` is the
    /// one exception, and it is not read by any query the UI runs. See ADR-0025. Every v2
    /// table is deliberately a rowid table, because each of them can be observed by a view.
    @Test func messageAddressIsTheOnlyTableWithoutARowid() async throws {
        let store = try MailStore.inMemory()
        let withoutRowid = try await store.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT name FROM sqlite_master
                     WHERE type = 'table' AND sql LIKE '%WITHOUT ROWID%'
                     ORDER BY name
                    """
            )
        }
        // FTS5 builds some of its own shadow tables WITHOUT ROWID. Nothing observes those
        // either, and they are not ours to choose.
        #expect(withoutRowid.filter { !SchemaDump.isGenerated($0) } == ["messageAddress"])
    }

    @Test func anInMemoryMirrorReportsNoFileSize() throws {
        #expect(try MailStore.inMemory().fileSizeOnDisk() == 0)
    }
}
