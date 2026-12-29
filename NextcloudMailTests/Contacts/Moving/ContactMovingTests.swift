// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

@Suite("Moving contacts, and what waits")
@MainActor
struct ContactMovingTests {
    // MARK: - Wording

    private func contact(_ id: Int64) -> ContactRecord {
        ContactRecord(id: id, addressBookId: 1, href: "/\(id)", vcard: "", displayName: "Person \(id)", syncedAt: 0)
    }

    private func stayed(_ reasons: [ContactMoveResult.Reason]) -> String? {
        var result = ContactMoveResult()
        for (index, reason) in reasons.enumerated() {
            result.skipped.append(.init(contactId: Int64(index), reason: reason))
        }
        return ContactMoveText.stayed(result, among: (0..<8).map { contact($0) }, book: "Work")
    }

    @Test func oneThatStayedIsNamed() {
        #expect(stayed([]) == nil)
        #expect(stayed([.alreadyThere]) == "“Person 0” is in “Work” already.")
        #expect(stayed([.duplicate]) == "“Work” has this contact already, so “Person 0” stayed where it is.")
        #expect(
            stayed([.cannotBeRemoved])
                == "“Person 0” is in an address book that does not let contacts go. You can clone it.")
        #expect(
            stayed([.stillArriving])
                == "“Person 0” is still on its way from your other account. Try again in a moment.")
        #expect(stayed([.gone]) == "“Person 0” is not here any more.")
    }

    @Test func severalThatStayedAreCountedByReason() {
        #expect(
            stayed([.duplicate, .alreadyThere, .duplicate, .cannotBeRemoved, .gone, .stillArriving]) == """
                6 contacts stayed where they are:
                2 have a copy in “Work”.
                1 is in “Work” already.
                1 is in an address book that does not let contacts go.
                1 is not here any more.
                1 is still on its way from your other account.
                """)
    }

    // MARK: - Doing it

    private struct Fixture {
        let store: MailStore
        let browser: ContactsBrowser
        let drainer: OperationDrainer
        let sessionId: String
        let loginId: Int64
        let books: [AddressBookRecord]

        func contacts(_ book: Int) async throws -> [ContactRecord] {
            try await store.contacts(addressBookId: try #require(books[book].id))
        }
    }

    /// Contacts, Work, and Recently contacted with one person; two people in Contacts, one of them in Work too.
    private func fixture() async throws -> Fixture {
        let server = try #require(URL(string: "https://contacts.example.invalid/"))
        let identity = ServerIdentity(serverURL: server, loginName: "me")
        let store = try MailStore.inMemory()
        let loginId = try #require(try await store.ensureLogin(identity).id)
        _ = try await store.upsert(accounts: [
            AccountWrite(identity: identity, remoteId: 1, name: "Me", emailAddress: "me@example.invalid", rawJSON: "{}")
        ])
        let home = "https://contacts.example.invalid/remote.php/dav/addressbooks/users/me/"
        let books = try await store.syncAddressBooks(
            [
                AddressBookRecord(loginId: loginId, url: home + "contacts/", displayName: "Contacts", position: 0),
                AddressBookRecord(loginId: loginId, url: home + "work/", displayName: "Work", position: 1),
                AddressBookRecord(
                    loginId: loginId, url: home + "z-app-generated--contactsinteraction--recent/",
                    displayName: "Recently contacted", isReadOnly: true, canRemoveCards: true, position: 2),
            ], loginId: loginId)
        for (book, uid) in [(0, "luke"), (0, "lane"), (1, "lane"), (2, "kirk")] {
            let href = "/remote.php/dav/addressbooks/users/me/\(book)/\(uid).vcf"
            try await store.upsert(
                contact: ContactRecord(
                    addressBookId: try #require(books[book].id), href: href, etag: "\"1\"", uid: uid,
                    vcard: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:\(uid)\r\nFN:\(uid)\r\nEND:VCARD\r\n", displayName: uid,
                    syncedAt: 1), emails: [])
        }
        let client = DAVClient(server: server, credentials: BasicCredentials(loginName: "me", appPassword: "x"))
        let configuration = MutationQueueConfiguration(dav: ContactWriteHandler(store: store, client: client))
        let queue = MutationQueue(store: store, configuration: configuration)
        let browser = ContactsBrowser(store: store, queue: { _ in queue })
        let sessionId = AccountSession.identifier(server: identity.serverURL, loginName: "me")
        while browser.login(sessionId).entries.count < 4 { try await Task.sleep(for: .milliseconds(5)) }
        return Fixture(
            store: store, browser: browser,
            drainer: OperationDrainer(store: store, loginId: loginId, configuration: configuration),
            sessionId: sessionId, loginId: loginId, books: books)
    }

    @Test func aSelectionMovesWhatItCanAndSaysTheRest() async throws {
        let f = try await fixture()
        await f.browser.move(try await f.contacts(0), to: f.books[1], sessionId: f.sessionId)
        #expect(Set(try await f.contacts(1).map(\.uid)) == ["lane", "luke"])
        #expect(try await f.contacts(0).map(\.uid) == ["lane"])
        #expect(f.browser.failure == "“Work” has this contact already, so “lane” stayed where it is.")
        #expect(f.browser.moving.editing == nil)
    }

    @Test func aRecentContactIsAddedAndThenEdited() async throws {
        let f = try await fixture()
        let kirk = try #require(try await f.contacts(2).first)
        await f.browser.move([kirk], to: f.books[0], sessionId: f.sessionId, opensEditor: true)
        let id = try #require(kirk.id)
        #expect(f.browser.moving.editing == .init(contactId: id, addressBookId: try #require(f.books[0].id)))
        #expect(f.browser.selection == [id] && f.browser.failure == nil)
    }

    @Test func theCopyOfOneContactIsSelected() async throws {
        let f = try await fixture()
        let luke = try #require(try await f.contacts(0).first { $0.uid == "luke" })
        await f.browser.clone([luke], into: f.books[0], sessionId: f.sessionId)
        let copy = try #require(try await f.contacts(0).first { $0.displayName == "luke" && $0.id != luke.id })
        #expect(f.browser.selection == [try #require(copy.id)])
        #expect(copy.uid != "luke")
        await f.browser.clone(try await f.contacts(0), into: f.books[1], sessionId: f.sessionId)
        #expect(try await f.contacts(1).count == 4)
    }

    // MARK: - What waits

    @Test func whatWaitsIsNamedGroupedAndTakenBack() async throws {
        let f = try await fixture()
        let (contacts, work) = (try await f.contacts(0), try #require(f.books[1].id))
        let luke = try #require(contacts.first { $0.uid == "luke" })
        let lane = try #require(contacts.first { $0.uid == "lane" })
        let actions = try #require(f.browser.actions(sessionId: f.sessionId))
        await f.browser.move([luke], to: f.books[1], sessionId: f.sessionId)
        try await actions.delete([lane], books: f.books)
        try await AddressBookActions(actions).share(
            f.books[1], with: ShareeSuggestion(shareWith: "A+B", type: "group", displayName: "The band"))
        // As the drainer leaves what the server refuses.
        let rows = try await f.store.pendingOperations(loginId: f.loginId)
        for row in rows where row.kind != "contactDelete" {
            try await f.store.reschedule(
                ids: [try #require(row.id)], attempts: 5, nextAttemptAt: .max,
                lastError: row.kind == "contactMove" ? "duplicate" : "refused")
        }

        let changes = ContactChanges(store: f.store, patience: .zero) { _ in f.drainer }
        while changes.counts != .init(problems: 2, waiting: 1) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(ContactChangesFooter.text(changes.counts) == "2 contact changes were not saved")
        let items = await changes.items()
        #expect(
            items.map { "\($0.reason) \($0.name): \($0.what)" } == [
                "duplicate luke: Move to “Work”", "waiting lane: Delete", "refused Work: Share with The band",
            ])

        #expect(await changes.discard(items.filter { $0.reason != .waiting }))
        #expect(await changes.items().map(\.name) == ["lane"])
        #expect(try await f.contacts(0).map(\.uid) == ["luke"])
        #expect(try await f.store.addressBookShares(addressBookId: work).isEmpty)
        while !changes.showsWaiting { try await Task.sleep(for: .milliseconds(5)) }
        #expect(changes.isShown && ContactChangesFooter.text(.init(waiting: 200)) == "200 contact changes are waiting")
        #expect(await changes.discard(await changes.items()))
        #expect(try await f.contacts(0).count == 2)
        while changes.isShown { try await Task.sleep(for: .milliseconds(5)) }
    }
}
