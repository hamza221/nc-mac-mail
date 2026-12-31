// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import GRDB
public import NCMailCore

// MARK: - Address books

extension MailStore {
    /// Reconciles the address book list with what CardDAV just enumerated, and answers with
    /// the rows as they now stand.
    ///
    /// Not a blind replace, because three columns are not the server's: `syncToken` and
    /// `lastSyncAt` are mirror bookkeeping — losing them would force a full re-sync of every
    /// book on every listing refresh — and `isEnabled` is the user's toggle. A book the
    /// server no longer lists is deleted, and its contacts cascade.
    @discardableResult
    public func syncAddressBooks(_ books: [AddressBookRecord], loginId: Int64) async throws -> [AddressBookRecord] {
        try await dbQueue.write { db in
            let urls = books.map(\.url)
            if urls.isEmpty {
                try db.execute(sql: "DELETE FROM addressBook WHERE loginId = ?", arguments: [loginId])
            } else {
                // `databaseQuestionMarks` already parenthesises: "(?,?,…)".
                let placeholders = databaseQuestionMarks(count: urls.count)
                try db.execute(
                    sql: "DELETE FROM addressBook WHERE loginId = ? AND url NOT IN \(placeholders)",
                    arguments: StatementArguments([loginId] + urls.map { $0 as (any DatabaseValueConvertible) })
                )
            }
            for book in books {
                try db.execute(
                    sql: """
                        INSERT INTO addressBook
                            (loginId, url, displayName, isReadOnly, canRemoveCards, isEnabled, sharedBy, position,
                             bookDescription)
                        VALUES
                            (:loginId, :url, :displayName, :isReadOnly, :canRemoveCards, :isEnabled, :sharedBy,
                             :position, :bookDescription)
                        ON CONFLICT (loginId, url) DO UPDATE SET
                            displayName = excluded.displayName,
                            isReadOnly = excluded.isReadOnly,
                            canRemoveCards = excluded.canRemoveCards,
                            sharedBy = excluded.sharedBy,
                            position = excluded.position,
                            bookDescription = excluded.bookDescription
                        """,
                    arguments: [
                        "loginId": loginId,
                        "url": book.url,
                        "displayName": book.displayName,
                        "isReadOnly": book.isReadOnly,
                        "canRemoveCards": book.canRemoveCards,
                        "isEnabled": book.isEnabled,
                        "sharedBy": book.sharedBy,
                        "position": book.position,
                        "bookDescription": book.bookDescription,
                    ]
                )
            }
            return try AddressBookRecord.fetchAll(
                db,
                sql: "SELECT * FROM addressBook WHERE loginId = ? ORDER BY position, displayName COLLATE NOCASE",
                arguments: [loginId]
            )
        }
    }

    /// Stamps a completed `sync-collection` round: the token to resume from, and when.
    public func setAddressBookSyncToken(_ token: String?, lastSyncAt: Int64, addressBookId: Int64) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "UPDATE addressBook SET syncToken = ?, lastSyncAt = ? WHERE id = ?",
                arguments: [token, lastSyncAt, addressBookId]
            )
        }
    }

    /// Makes the next pass read these books from the start. It fetches only the cards that differ,
    /// among them those a pass left alone for a queued write that was then thrown away.
    public func forgetAddressBookSyncTokens(_ addressBookIds: Set<Int64>) async throws {
        guard !addressBookIds.isEmpty else { return }
        try await dbQueue.write { db in
            try db.execute(
                sql: """
                    UPDATE addressBook SET syncToken = NULL
                     WHERE id IN \(databaseQuestionMarks(count: addressBookIds.count))
                    """,
                arguments: StatementArguments(addressBookIds))
        }
    }

    /// The user's include-this-book toggle, which is local state and survives every sync.
    public func setAddressBookEnabled(_ enabled: Bool, addressBookId: Int64) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "UPDATE addressBook SET isEnabled = ? WHERE id = ?",
                arguments: [enabled, addressBookId]
            )
        }
    }

    public func addressBooks(loginId: Int64) async throws -> [AddressBookRecord] {
        try await dbQueue.read { db in
            try AddressBookRecord.fetchAll(
                db,
                sql: "SELECT * FROM addressBook WHERE loginId = ? ORDER BY position, displayName COLLATE NOCASE",
                arguments: [loginId]
            )
        }
    }

    public func addressBook(id: Int64) async throws -> AddressBookRecord? {
        try await dbQueue.read { db in try AddressBookRecord.fetchOne(db, key: id) }
    }

    public func observeAddressBooks(loginId: Int64) -> StoreObservation<[AddressBookRecord]> {
        observation { db in
            try AddressBookRecord.fetchAll(
                db,
                sql: "SELECT * FROM addressBook WHERE loginId = ? ORDER BY position, displayName COLLATE NOCASE",
                arguments: [loginId]
            )
        }
    }
}

// MARK: - Shares (ADR-0155)

extension MailStore {
    private static let sharesOfABook = """
        SELECT * FROM addressBookShare WHERE addressBookId = ?
         ORDER BY coalesce(displayName, principal) COLLATE NOCASE, id
        """

    /// Who a book is shared with, by name. Only the login's own books have any: the server does not
    /// tell somebody a book was shared with who the others are.
    public func addressBookShares(addressBookId: Int64) async throws -> [AddressBookShareRecord] {
        try await dbQueue.read { db in
            try AddressBookShareRecord.fetchAll(db, sql: Self.sharesOfABook, arguments: [addressBookId])
        }
    }

    public func observeAddressBookShares(addressBookId: Int64) -> StoreObservation<[AddressBookShareRecord]> {
        observation { db in
            try AddressBookShareRecord.fetchAll(db, sql: Self.sharesOfABook, arguments: [addressBookId])
        }
    }

    /// Makes a book's shares what the server just listed.
    ///
    /// - Parameter held: principals a queued write is about. Theirs stay as they are.
    public func syncAddressBookShares(
        _ shares: [AddressBookShareRecord], addressBookId: Int64, held: Set<String> = []
    ) async throws {
        try await dbQueue.write { db in
            let current = try AddressBookShareRecord.fetchAll(
                db, sql: Self.sharesOfABook, arguments: [addressBookId])
            let listed = Set(shares.map(\.principal))
            for row in current where !listed.contains(row.principal) && !held.contains(row.principal) {
                _ = try row.delete(db)
            }
            for var share in shares where !held.contains(share.principal) {
                let before = current.first { $0.principal == share.principal }
                share.id = before?.id
                if share != before { try share.save(db) }
            }
        }
    }

    /// One share as the user has just left it, or, with nil, no share.
    public func setAddressBookShare(
        _ share: AddressBookShareRecord?, principal: String, addressBookId: Int64
    ) async throws {
        try await dbQueue.write { db in
            // A book that was deleted meanwhile has taken its shares with it.
            guard try AddressBookRecord.exists(db, key: addressBookId) else { return }
            guard var share else {
                return try db.execute(
                    sql: "DELETE FROM addressBookShare WHERE addressBookId = ? AND principal = ?",
                    arguments: [addressBookId, principal])
            }
            share.id = nil
            share.addressBookId = addressBookId
            share.principal = principal
            try share.upsert(db)
        }
    }

    /// The server has done what the row says. Nothing happens when the user has changed it again since.
    public func settleAddressBookShare(
        principal: String, addressBookId: Int64, _ change: AddressBookShareRecord.PendingChange, canWrite: Bool? = nil
    ) async throws {
        try await dbQueue.write { db in
            let row = try AddressBookShareRecord.fetchOne(
                db, sql: "SELECT * FROM addressBookShare WHERE addressBookId = ? AND principal = ?",
                arguments: [addressBookId, principal])
            guard var row, row.pendingChange == change, canWrite == nil || canWrite == row.canWrite else { return }
            if change == .removing {
                _ = try row.delete(db)
            } else {
                row.pendingChange = nil
                try row.update(db)
            }
        }
    }
}

// MARK: - Contacts

extension MailStore {
    /// Writes one card and everything derived from it — the emails, the phones, the group
    /// members, the categories, the search row — in one transaction, and answers with the row.
    ///
    /// `search` is what the card's own text adds to the search. A caller that has the card parsed
    /// passes it; without it the text in `contact` is read, so no caller can leave it out.
    ///
    /// `(addressBookId, href)` finds an existing row, so a card updated on the server keeps
    /// its local id and every observation of it fires. The children are rewritten rather than
    /// merged because the vCard is authoritative: whatever it says now is the whole truth
    /// (same argument as v1's address rewrite).
    ///
    /// The search row is a delete-and-insert, unlike `messageSearch`'s column-wise update:
    /// every indexed column comes from this one write, so there is no previously stored text
    /// to preserve (ADR-0024 still owns the deletes that happen behind Swift's back).
    @discardableResult
    public func upsert(
        contact: ContactRecord,
        emails: [ContactEmailRecord] = [],
        phones: [ContactPhoneRecord] = [],
        memberUids: [String] = [],
        search: ContactSearchText? = nil
    ) async throws -> ContactRecord {
        let text = search ?? ContactSearchText(vcard: contact.vcard)
        return try await dbQueue.write { db in
            try Self.write(contact, emails: emails, phones: phones, memberUids: memberUids, search: text, in: db)
        }
    }

    /// The outcome of a write that was sent, unless the user has changed the card again since.
    ///
    /// The card is found by its row and stays where it is now, which after a move is not where
    /// `contact` says it is.
    ///
    /// - Parameter sent: applied only while the mirror still holds this text.
    /// - Returns: whether it was.
    @discardableResult
    public func settle(
        contactId: Int64,
        holding sent: String,
        with contact: ContactRecord,
        emails: [ContactEmailRecord],
        phones: [ContactPhoneRecord],
        memberUids: [String],
        search: ContactSearchText
    ) async throws -> Bool {
        try await dbQueue.write { db in
            guard let current = try ContactRecord.fetchOne(db, key: contactId), current.vcard == sent else {
                return false
            }
            var row = contact
            row.addressBookId = current.addressBookId
            row.href = current.href
            row.isFavorite = current.isFavorite
            try Self.write(row, emails: emails, phones: phones, memberUids: memberUids, search: search, in: db)
            return true
        }
    }

    @discardableResult
    private static func write(
        _ contact: ContactRecord,
        emails: [ContactEmailRecord],
        phones: [ContactPhoneRecord],
        memberUids: [String],
        search: ContactSearchText,
        in db: Database
    ) throws -> ContactRecord {
        var row = contact
        row.id = nil
        try row.upsert(db)
        guard
            let contactId = try Int64.fetchOne(
                db,
                sql: "SELECT id FROM contact WHERE addressBookId = ? AND href = ?",
                arguments: [contact.addressBookId, contact.href]
            )
        else {
            throw MailStoreError.rowVanished(table: "contact", remoteId: contact.addressBookId)
        }
        row.id = contactId

        try db.execute(sql: "DELETE FROM contactEmail WHERE contactId = ?", arguments: [contactId])
        for email in emails {
            var child = email
            child.id = nil
            child.contactId = contactId
            try child.insert(db)
        }
        try db.execute(sql: "DELETE FROM contactPhone WHERE contactId = ?", arguments: [contactId])
        for phone in phones {
            var child = phone
            child.id = nil
            child.contactId = contactId
            try child.insert(db)
        }
        try db.execute(sql: "DELETE FROM contactGroupMember WHERE groupId = ?", arguments: [contactId])
        for memberUid in memberUids {
            var child = ContactGroupMemberRecord(groupId: contactId, memberUid: memberUid)
            try child.insert(db)
        }

        try db.execute(sql: "DELETE FROM contactCategory WHERE contactId = ?", arguments: [contactId])
        try db.execute(sql: "DELETE FROM contactSearch WHERE rowid = ?", arguments: [contactId])
        try ContactSearchRow(
            name: ContactSearchRow.name([row.displayName, row.givenName, row.familyName, row.nickname]),
            emails: emails.map(\.email).joined(separator: " "),
            organization: row.organization ?? "",
            text: search
        ).insert(db, contactId: contactId)
        return row
    }

    /// Removes one card by the identity CardDAV reports deletions under. The children cascade
    /// and the trigger takes the search row.
    public func deleteContact(addressBookId: Int64, href: String) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "DELETE FROM contact WHERE addressBookId = ? AND href = ?",
                arguments: [addressBookId, href]
            )
        }
    }

    public func contact(id: Int64) async throws -> ContactRecord? {
        try await dbQueue.read { db in
            try ContactRecord.fetchOne(db, sql: "SELECT * FROM contact WHERE id = ?", arguments: [id])
        }
    }

    public func contact(addressBookId: Int64, href: String) async throws -> ContactRecord? {
        try await dbQueue.read { db in
            try ContactRecord.fetchOne(
                db, sql: "SELECT * FROM contact WHERE addressBookId = ? AND href = ?", arguments: [addressBookId, href])
        }
    }

    /// The vCard UIDs in a book, which holds each at most once.
    public func contactUIDs(addressBookId: Int64) async throws -> Set<String> {
        try await dbQueue.read { db in
            try String.fetchSet(
                db, sql: "SELECT uid FROM contact WHERE addressBookId = ? AND uid IS NOT NULL",
                arguments: [addressBookId])
        }
    }

    /// Removes a card that is gone on the server, unless the user has changed it since: that change
    /// creates it again.
    public func deleteContact(id: Int64, holding vcard: String) async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM contact WHERE id = ? AND vcard = ?", arguments: [id, vcard])
        }
    }

    /// One book's cards, people and groups alike, in list order.
    public func contacts(addressBookId: Int64) async throws -> [ContactRecord] {
        try await dbQueue.read { db in
            try ContactRecord.fetchAll(
                db,
                sql: "SELECT * FROM contact WHERE addressBookId = ? ORDER BY displayName COLLATE NOCASE, id",
                arguments: [addressBookId]
            )
        }
    }

    public func observeContacts(addressBookId: Int64) -> StoreObservation<[ContactRecord]> {
        observation { db in
            try ContactRecord.fetchAll(
                db,
                sql: "SELECT * FROM contact WHERE addressBookId = ? ORDER BY displayName COLLATE NOCASE, id",
                arguments: [addressBookId]
            )
        }
    }

    public func observeContact(id: Int64) -> StoreObservation<ContactRecord?> {
        observation { db in
            try ContactRecord.fetchOne(db, sql: "SELECT * FROM contact WHERE id = ?", arguments: [id])
        }
    }

    public func contactEmails(contactId: Int64) async throws -> [ContactEmailRecord] {
        try await dbQueue.read { db in
            try ContactEmailRecord.fetchAll(
                db,
                sql: "SELECT * FROM contactEmail WHERE contactId = ? ORDER BY position",
                arguments: [contactId]
            )
        }
    }

    public func contactPhones(contactId: Int64) async throws -> [ContactPhoneRecord] {
        try await dbQueue.read { db in
            try ContactPhoneRecord.fetchAll(
                db,
                sql: "SELECT * FROM contactPhone WHERE contactId = ? ORDER BY position",
                arguments: [contactId]
            )
        }
    }

    /// A group's members that are mirrored, resolved through `contact.uid`. A member whose
    /// card has not arrived yet is simply not in the answer, and will be once it lands.
    public func members(ofGroup groupId: Int64) async throws -> [ContactRecord] {
        try await dbQueue.read { db in
            try ContactRecord.fetchAll(
                db,
                sql: """
                    SELECT c.* FROM contact c
                    JOIN contactGroupMember m ON m.memberUid = c.uid
                    WHERE m.groupId = ?
                    ORDER BY c.displayName COLLATE NOCASE, c.id
                    """,
                arguments: [groupId]
            )
        }
    }

    /// The cards carrying one address, for the sender card and avatar resolution. Only
    /// enabled books answer, because disabling a book is supposed to hide its people.
    public func contacts(withEmail email: String) async throws -> [ContactRecord] {
        try await dbQueue.read { db in
            try ContactRecord.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT c.* FROM contact c
                    JOIN contactEmail e ON e.contactId = c.id
                    JOIN addressBook b ON b.id = c.addressBookId
                    WHERE e.email = ? COLLATE NOCASE AND b.isEnabled
                    ORDER BY c.displayName COLLATE NOCASE, c.id
                    """,
                arguments: [email]
            )
        }
    }

    // MARK: Favourites (WS-35, ADR-0092)

    /// One card's favourite flag: the queue's local effect of a `contactFavorite`, and its
    /// Discard. Nothing else in the row changes, so the vCard and ETag stay the server's.
    public func setContactFavorite(_ favorite: Bool, contactId: Int64) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "UPDATE contact SET isFavorite = ? WHERE id = ?", arguments: [favorite, contactId])
        }
    }

    /// Applies one book's favourite listing: exactly the cards in `favoriteHrefs` are
    /// favourites, except the `heldHrefs` a queued toggle owns. Answers how many rows moved.
    ///
    /// A whole-book statement rather than per-card updates, because the listing is the
    /// truth for every card in it — the toggle moves no ETag, so there is nothing else to
    /// compare against (measured, ADR-0092).
    @discardableResult
    public func syncContactFavorites(
        addressBookId: Int64, favoriteHrefs: Set<String>, heldHrefs: Set<String> = []
    ) async throws -> Int {
        try await dbQueue.write { db in
            let rows = try Row.fetchAll(
                db, sql: "SELECT id, href, isFavorite FROM contact WHERE addressBookId = ?",
                arguments: [addressBookId])
            var moved = 0
            for row in rows {
                let href: String = row["href"]
                guard !heldHrefs.contains(href) else { continue }
                let wanted = favoriteHrefs.contains(href)
                let current: Bool = row["isFavorite"]
                guard wanted != current else { continue }
                let id: Int64 = row["id"]
                try db.execute(sql: "UPDATE contact SET isFavorite = ? WHERE id = ?", arguments: [wanted, id])
                moved += 1
            }
            return moved
        }
    }

    /// Every card of one login's enabled books, people and groups alike, favourites first and
    /// then by display name — the Contacts section's "All contacts" before the list's own sort.
    public func observeContacts(loginId: Int64) -> StoreObservation<[ContactRecord]> {
        observation { db in
            try ContactRecord.fetchAll(
                db,
                sql: """
                    SELECT c.* FROM contact c
                    JOIN addressBook b ON b.id = c.addressBookId
                    WHERE b.loginId = ? AND b.isEnabled
                    ORDER BY c.isFavorite DESC, c.displayName COLLATE NOCASE, c.id
                    """,
                arguments: [loginId]
            )
        }
    }
}
