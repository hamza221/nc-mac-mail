// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import GRDB

extension MailStore {
    // MARK: - Writing

    /// Writes a page of envelopes, their addresses and their search-index rows in one
    /// transaction.
    ///
    /// One transaction is not tidiness. A crash between the envelope and its index row would
    /// leave a message that exists and cannot be found, and nothing would ever notice: the
    /// backfill would not revisit it, because as far as the cursor is concerned it is done.
    ///
    /// An envelope the mirror already holds, column for column and tag for tag, is left
    /// alone. The server sends back every message a sync asks about whether it changed or
    /// not, so this is the ordinary case, and a page of nothing new changes no row and wakes
    /// no observation.
    /// - Returns: the local id of each envelope, in the order they were given.
    @discardableResult
    public func upsert(envelopes: [EnvelopeWrite]) async throws -> [Int64] {
        guard !envelopes.isEmpty else { return [] }
        return try await dbQueue.write { db in
            try envelopes.map { envelope in
                if let unchanged = try Self.unchangedMessageId(envelope, in: db) { return unchanged }
                return try Self.upsert(envelope, in: db)
            }
        }
    }

    /// Writes only the envelopes the mirror does not have, for server search hits: they
    /// arrive outside the sync, so they must not overwrite a row the user has changed since.
    ///
    /// A message with a queued operation is skipped as well. Its row is missing because the
    /// user deleted it, and writing it back would undo that on screen until the queue drains.
    /// A thread operation names one member's id, so the others are matched by thread.
    /// - Returns: how many were written.
    public func insertMissing(envelopes: [EnvelopeWrite]) async throws -> Int {
        guard !envelopes.isEmpty else { return 0 }
        return try await dbQueue.write { db in
            var inserted = 0
            for envelope in envelopes {
                let lookup = try db.cachedStatement(
                    sql: """
                        SELECT EXISTS (SELECT 1 FROM message WHERE accountId = :accountId AND remoteId = :remoteId)
                            OR EXISTS (
                                SELECT 1 FROM pendingOperation
                                 WHERE accountId = :accountId
                                   AND (json_extract(payloadJSON, '$.remoteId') = :remoteId
                                        OR threadRootId = :threadRootId))
                        """
                )
                lookup.arguments = [
                    "accountId": envelope.accountId, "remoteId": envelope.remoteId,
                    "threadRootId": envelope.threadRootId,
                ]
                guard try Bool.fetchOne(lookup) != true else { continue }
                _ = try Self.upsert(envelope, in: db)
                inserted += 1
            }
            return inserted
        }
    }

    private static func upsert(_ envelope: EnvelopeWrite, in db: Database) throws -> Int64 {
        try envelope.upsert(db)
        // The write carries the server's id, not the mirror's, so the local id has
        // to be read back before anything can point at the row. A cached statement
        // seeking `idxMessageAccountRemote`, because this runs once per envelope of
        // every page of every mailbox (ADR-0033).
        let lookup = try db.cachedStatement(
            sql: "SELECT id FROM message WHERE accountId = ? AND remoteId = ?"
        )
        lookup.arguments = [envelope.accountId, envelope.remoteId]
        guard let messageId = try Int64.fetchOne(lookup) else {
            throw MailStoreError.rowVanished(table: "message", remoteId: envelope.remoteId)
        }

        // Rewritten rather than merged: a recipient removed server-side has to
        // disappear here too, and the addresses of one message are a handful of rows.
        try db.execute(
            sql: "DELETE FROM messageAddress WHERE messageId = ?",
            arguments: [messageId]
        )
        for address in addressRecords(envelope, messageId: messageId) { try address.insert(db) }

        try replaceTags(envelope.tags, messageId: messageId, accountId: envelope.accountId, in: db)

        try SearchIndexWriter.indexEnvelope(
            messageId: messageId,
            subject: envelope.subject,
            preview: envelope.previewText,
            people: envelope.indexedPeople,
            in: db
        )
        return messageId
    }

    /// The local id of the stored message `envelope` would rewrite with what it already holds.
    ///
    /// Every column is compared and not only `rawJSON`, because a local change moves a flag
    /// and leaves `rawJSON` as the server last sent it: when the server turns that change
    /// down, its envelope arrives with the same `rawJSON` and has to win. Tags change locally
    /// too, so they are compared as rows, and so are the addresses. The search text follows
    /// from those and is not.
    private static func unchangedMessageId(_ envelope: EnvelopeWrite, in db: Database) throws -> Int64? {
        let columns = try envelope.databaseDictionary
        let same = try db.cachedStatement(sql: EnvelopeWrite.unchangedSQL)
        same.arguments = StatementArguments(EnvelopeWrite.comparedColumns.map { columns[$0] ?? .null })
        guard let messageId = try Int64.fetchOne(same) else { return nil }

        let addresses = try db.cachedStatement(sql: "SELECT * FROM messageAddress WHERE messageId = ?")
        addresses.arguments = [messageId]
        guard
            try Set(MessageAddressRecord.fetchAll(addresses))
                == Set(addressRecords(envelope, messageId: messageId))
        else { return nil }

        let tags = try db.cachedStatement(
            sql: """
                SELECT tag.remoteId, tag.imapLabel, tag.displayName, tag.color
                  FROM messageTag JOIN tag ON tag.id = messageTag.tagId
                 WHERE messageTag.messageId = ?
                """
        )
        tags.arguments = [messageId]
        let stored = try Row.fetchAll(tags).map { row in
            TagWrite(
                remoteId: row["remoteId"], imapLabel: row["imapLabel"],
                displayName: row["displayName"], color: row["color"]
            )
        }
        return Set(stored) == Set(envelope.tags) ? messageId : nil
    }

    /// `position` counts within one header, in the order that header listed the addresses.
    private static func addressRecords(_ envelope: EnvelopeWrite, messageId: Int64) -> [MessageAddressRecord] {
        var nextPosition: [AddressKind: Int] = [:]
        return envelope.addresses.map { address in
            let position = nextPosition[address.kind, default: 0]
            nextPosition[address.kind] = position + 1
            return MessageAddressRecord(
                messageId: messageId,
                kind: address.kind,
                position: position,
                email: address.email,
                label: address.label
            )
        }
    }

    /// Removes messages the server no longer has. The trigger takes their index rows.
    public func deleteMessages(ids: [Int64]) async throws {
        guard !ids.isEmpty else { return }
        try await dbQueue.write { db in
            try db.execute(
                sql: "DELETE FROM message WHERE id IN \(databaseQuestionMarks(count: ids.count))",
                arguments: StatementArguments(ids)
            )
        }
    }

    // MARK: - Reading

    /// A window onto one mailbox, newest first.
    ///
    /// `range` is a row window, not a page number: the list asks for `0..<60`, then `0..<120`
    /// as it scrolls. Fifty thousand rows never become a fifty-thousand-element array.
    public func messages(mailboxId: Int64, view: ListView, range: Range<Int>) async throws -> [MessageRow] {
        try await messages(query: MessageListQuery(mailboxIds: [mailboxId]), view: view, order: .newest, range: range)
    }

    public func observeMessages(
        mailboxId: Int64,
        view: ListView,
        range: Range<Int>
    ) -> StoreObservation<[MessageRow]> {
        observeMessages(query: MessageListQuery(mailboxIds: [mailboxId]), view: view, order: .newest, range: range)
    }

    /// Every message of one thread, oldest first, which is how a conversation reads.
    public func observeThread(rootId: String, mailboxId: Int64) -> StoreObservation<[MessageRow]> {
        observation { db in
            try MessageRow.fetchAll(
                db,
                sql: MessageSQL.thread,
                arguments: ["mailboxId": mailboxId, "rootId": rootId]
            )
        }
    }

    /// How many messages the conversation `rootId` holds in the account, counted the way the
    /// web's `Thread.vue` counts it for the summary gate: every mailbox but Trash and Junk —
    /// a reply in Sent counts — or only `mailboxId` when that is Trash or Junk itself.
    public func conversationSize(rootId: String, accountId: Int64, mailboxId: Int64) async throws -> Int {
        try await dbQueue.read { db in
            try Int.fetchOne(
                db,
                sql: MessageSQL.conversationSize,
                arguments: ["accountId": accountId, "rootId": rootId, "mailboxId": mailboxId]
            ) ?? 0
        }
    }

    public func message(id: Int64) async throws -> MessageRecord? {
        try await dbQueue.read { db in
            try MessageRecord.fetchOne(db, sql: "SELECT * FROM message WHERE id = ?", arguments: [id])
        }
    }

    /// Every mirrored copy of the message whose `Message-ID` header is exactly
    /// `messageIdHeader` (angle brackets included, as the server stores it), newest first.
    /// One message filed in two mailboxes is two rows. For `ncmail://open/<Message-ID>`
    /// (WS-42): a one-off read when a link is opened, so there is no index behind it — a
    /// scan of 10 000 rows measured in WS-42's report.
    public func messages(messageIdHeader: String) async throws -> [MessageRecord] {
        try await dbQueue.read { db in
            try MessageRecord.fetchAll(
                db,
                sql: "SELECT * FROM message WHERE messageId = ? ORDER BY sentAt DESC, id DESC",
                arguments: [messageIdHeader]
            )
        }
    }

    /// Every address on one message, in header order: `from`, then `to`, `cc`, `bcc` and
    /// `replyTo`, each in the order the header listed them.
    ///
    /// `message` denormalises only the sender, into `fromEmail` and `fromLabel`. Everybody
    /// else is here, and this is the reader for them — without it a caller has to decode the
    /// envelope back out of `message.rawJSON` to list recipients.
    ///
    /// A read and not an observation: `messageAddress` is `WITHOUT ROWID`, so SQLite's update
    /// hook never fires for it and a `ValueObservation` over it could never deliver a second
    /// value ([ADR-0025](../../../../docs/decisions/0025-rowid-tables-for-anything-observed.md)).
    /// The rows are rewritten by the same transaction that writes the envelope, so a caller
    /// observing the message re-reads these and is never stale.
    public func addresses(messageId: Int64) async throws -> [MessageAddressRecord] {
        try await dbQueue.read { db in
            try MessageAddressRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM messageAddress
                     WHERE messageId = :messageId
                     ORDER BY CASE kind
                        WHEN 'from' THEN 0 WHEN 'to' THEN 1 WHEN 'cc' THEN 2
                        WHEN 'bcc' THEN 3 ELSE 4 END,
                        position
                    """,
                arguments: ["messageId": messageId]
            )
        }
    }

    /// The next slice of stage-2 work: the account's newest messages with no body yet.
    ///
    /// Newest first because recency is what people open, and bounded because the scheduler
    /// holds a fixed number in flight rather than a list of everything outstanding.
    public func nextBodyBackfillBatch(accountId: Int64, limit: Int) async throws -> [BodyBackfillItem] {
        try await dbQueue.read { db in
            try BodyBackfillItem.fetchAll(
                db,
                sql: """
                    SELECT id, remoteId FROM message
                     WHERE accountId = :accountId AND bodyState = 'missing'
                     ORDER BY sentAt DESC
                     LIMIT :limit
                    """,
                arguments: ["accountId": accountId, "limit": limit]
            )
        }
    }
}

/// The list queries. `flatList` and `threadedList` are the single-mailbox, newest-first,
/// unfiltered shapes of ``list(query:view:order:)``, kept by name so the plan tests pin the
/// hot path.
enum MessageSQL {
    /// One mailbox, newest first, straight down `idxMessageMailboxSent`.
    ///
    /// `ORDER BY m.sentAt DESC` and nothing else, deliberately. Adding `, m.id DESC` to break
    /// ties reads better and costs the index: `sentAt` is the last term
    /// `idxMessageMailboxSent` can satisfy, so SQLite sorts for the second one, and a sorted
    /// result cannot be cut short by the LIMIT. Measured over 50,000 rows that took the
    /// threaded list from 0.4 ms to 201 ms. Two messages with the same `dateInt` come out in
    /// index order, which is by ascending server id and stable across inserts, so a window
    /// does not reshuffle under a scrolling list.
    static let flatList = list(query: MessageListQuery(mailboxIds: [0]), view: .flat, order: .newest).sql

    /// The newest message of each thread, plus the thread's size and unread count.
    ///
    /// The shape matters. Walking `idxMessageMailboxSent` newest-first and asking of each row
    /// "are you the newest in your thread?" stops after `limit` matches, so the cost follows
    /// the window rather than the mailbox. A `GROUP BY threadRootId` would be correct and would
    /// visit all fifty thousand rows to return fifty.
    ///
    /// The counts are correlated subqueries, so they run for the rows that survive the window
    /// and no others — but only while the ORDER BY needs no sorter. See the note on
    /// ``flatList``: a sorter buffers every qualifying row before the LIMIT bites, which meant
    /// two counts for all ten thousand threads instead of for fifty.
    ///
    /// Both the counts and the newest-in-thread test seek `idxMessageThread`, which
    /// `MessageQueryTests.theThreadedListUsesTheThreadIndex` asserts. The unread count is a
    /// `sum` over the thread rather than a `count` with `AND c.isSeen = 0`, and that is the
    /// difference between 1 ms and 196 ms. With `isSeen` in the WHERE clause SQLite preferred
    /// `idxMessageMailboxSeen`, which matches every unread message in the mailbox and then
    /// filters by thread — sixteen thousand rows visited per list row instead of five.
    ///
    /// A NULL `threadRootId` is its own thread of one. `=` never matches NULL in SQL, so
    /// without the explicit branch every unthreaded message in the mailbox would vanish from
    /// the list.
    static let threadedList = list(query: MessageListQuery(mailboxIds: [0]), view: .threaded, order: .newest).sql

    /// One thread, oldest first.
    static let thread = """
        SELECT
            \(MessageRow.selection),
            1 AS threadCount,
            (CASE WHEN m.isSeen THEN 0 ELSE 1 END) AS threadUnreadCount
        FROM message m
        WHERE m.mailboxId = :mailboxId AND m.threadRootId = :rootId
        ORDER BY m.sentAt ASC, m.id ASC
        """

    /// The size of one conversation across the account; see `conversationSize`.
    static let conversationSize = """
        SELECT COUNT(*)
        FROM message m
        JOIN mailbox b ON b.id = m.mailboxId
        WHERE m.accountId = :accountId AND m.threadRootId = :rootId AND (
            CASE WHEN (SELECT specialRole FROM mailbox WHERE id = :mailboxId) IN ('trash', 'junk')
            THEN m.mailboxId = :mailboxId
            ELSE COALESCE(b.specialRole, '') NOT IN ('trash', 'junk')
            END
        )
        """
}

/// `(?, ?, ?)` for an `IN` clause of `count` values.
func databaseQuestionMarks(count: Int) -> String {
    "(" + Array(repeating: "?", count: count).joined(separator: ", ") + ")"
}
