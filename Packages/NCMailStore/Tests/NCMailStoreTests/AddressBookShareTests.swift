// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import GRDB
import NCMailCore
import Testing

@testable import NCMailStore

/// WS-65: shares of an address book, whether its cards may leave it, and a card that moves.
@Suite("Address book shares and moved contacts")
struct AddressBookShareTests {
    private static let alice = "principal:principals/users/alice"
    private static let staff = "principal:principals/groups/staff"

    private func mirror() async throws -> (store: MailStore, books: [Int64]) {
        let store = try MailStore.inMemory()
        let login = try await store.ensureLogin(ServerIdentity(serverURL: "https://a.example/", loginName: "ada"))
        let loginId = try #require(login.id)
        let books = try await store.syncAddressBooks(
            [
                AddressBookRecord(loginId: loginId, url: "https://a.example/one/", position: 0),
                AddressBookRecord(loginId: loginId, url: "https://a.example/two/", position: 1),
            ], loginId: loginId)
        return (store, try books.map { try #require($0.id) })
    }

    @Test func theMigrationKeepsBooksAndLetsCardsLeaveTheWritableOnes() async throws {
        let queue = try DatabaseQueue()
        try MailStoreMigrations.migrator.migrate(queue, upTo: "calendarRemoval")
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO login (id, serverURL, loginName) VALUES (1, 'https://a.example/', 'ada');
                    INSERT INTO addressBook (id, loginId, url, isReadOnly, syncToken) VALUES (4, 1, 'one', 0, 't');
                    INSERT INTO addressBook (id, loginId, url, isReadOnly) VALUES (5, 1, 'two', 1);
                    INSERT INTO contact (id, addressBookId, href, vcard, syncedAt) VALUES (9, 4, 'h', 'v', 1);
                    """)
        }

        try MailStoreMigrations.migrator.migrate(queue)

        try await queue.read { db in
            let books = try AddressBookRecord.order(Column("id")).fetchAll(db)
            #expect(books.map(\.canRemoveCards) == [true, false])
            #expect(books.first?.syncToken == "t")
            #expect(try ContactRecord.fetchOne(db, key: 9)?.addressBookId == 4)
            #expect(try AddressBookShareRecord.fetchCount(db) == 0)
        }
    }

    @Test func aListingReplacesTheSharesAndLeavesTheHeldOnesAlone() async throws {
        let (store, books) = try await mirror()
        let book = books[0]
        try await store.syncAddressBookShares(
            [
                AddressBookShareRecord(addressBookId: book, principal: Self.staff, displayName: "Staff"),
                AddressBookShareRecord(
                    addressBookId: book, principal: Self.alice, displayName: "Alice", canWrite: true),
            ], addressBookId: book)
        let first = try await store.addressBookShares(addressBookId: book)
        #expect(first.map(\.displayName) == ["Alice", "Staff"])
        #expect(first.map(\.kind) == [.user, .group])

        var removing = first[0]
        removing.pendingChange = .removing
        try await store.setAddressBookShare(removing, principal: Self.alice, addressBookId: book)
        try await store.syncAddressBookShares([], addressBookId: book, held: [Self.alice])

        let left = try await store.addressBookShares(addressBookId: book)
        #expect(left.map(\.principal) == [Self.alice])
        #expect(left.first?.pendingChange == .removing)
        #expect(left.first?.id == first[0].id)
        #expect(try await store.addressBookShares(addressBookId: books[1]).isEmpty)
    }

    @Test func settlingAShareLeavesANewerChangeAlone() async throws {
        let (store, books) = try await mirror()
        let book = books[0]
        func set(_ canWrite: Bool, _ change: AddressBookShareRecord.PendingChange) async throws {
            try await store.setAddressBookShare(
                AddressBookShareRecord(
                    addressBookId: book, principal: Self.alice, canWrite: canWrite, pendingChange: change),
                principal: Self.alice, addressBookId: book)
        }
        func row() async throws -> AddressBookShareRecord? {
            try await store.addressBookShares(addressBookId: book).first
        }
        try await set(true, .saving)
        try await store.settleAddressBookShare(
            principal: Self.alice, addressBookId: book, .saving, canWrite: false)
        #expect(try await row()?.pendingChange == .saving)
        try await store.settleAddressBookShare(principal: Self.alice, addressBookId: book, .saving, canWrite: true)
        #expect(try await row()?.pendingChange == nil)
        try await store.settleAddressBookShare(principal: Self.alice, addressBookId: book, .removing)
        #expect(try await row() != nil)
        try await set(true, .removing)
        try await store.settleAddressBookShare(principal: Self.alice, addressBookId: book, .removing)
        #expect(try await row() == nil)
    }

    @Test func aMovedContactKeepsItsRowAndEverythingOnIt() async throws {
        let (store, books) = try await mirror()
        let card = try await store.upsert(
            contact: ContactRecord(
                addressBookId: books[0], href: "/one/a.vcf", etag: "\"1\"", uid: "a", vcard: "text",
                displayName: "Ada", isFavorite: true, syncedAt: 1),
            emails: [ContactEmailRecord(contactId: 0, position: 0, email: "ada@example.org")])
        let id = try #require(card.id)

        try await store.finish(
            ids: [],
            applying: [
                LocalEffect(
                    messageIds: [],
                    rows: [.moveContact(id: id, addressBookId: books[1], href: "/two/b.vcf", forgetsETag: false)])
            ])

        let moved = try #require(try await store.contact(id: id))
        #expect(moved.addressBookId == books[1] && moved.href == "/two/b.vcf")
        #expect(moved.isFavorite && moved.etag == "\"1\"")
        #expect(try await store.contactEmails(contactId: id).count == 1)
        #expect(try await store.contacts(addressBookId: books[0]).isEmpty)

        // The answer to a write that named the old address lands where the card is now.
        var stored = card
        stored.vcard = "newer"
        stored.etag = "\"2\""
        #expect(
            try await store.settle(
                contactId: id, holding: "text", with: stored, emails: [], phones: [], memberUids: [],
                search: ContactSearchText()))
        let settled = try #require(try await store.contact(id: id))
        #expect(settled.href == "/two/b.vcf" && settled.etag == "\"2\"" && settled.isFavorite)
        #expect(
            try await store.settle(
                contactId: id, holding: "text", with: card, emails: [], phones: [], memberUids: [],
                search: ContactSearchText()) == false)

        // To a book that is gone: nothing.
        try await store.finish(
            ids: [],
            applying: [
                LocalEffect(
                    messageIds: [], rows: [.moveContact(id: id, addressBookId: 99, href: "x", forgetsETag: true)])
            ])
        #expect(try await store.contact(id: id)?.addressBookId == books[1])
    }
}
