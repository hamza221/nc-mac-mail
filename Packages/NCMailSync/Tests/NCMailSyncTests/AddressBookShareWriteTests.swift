// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Testing

@testable import NCMailSync

/// Who an address book is shared with (ADR-0155), leaving one, and the social picture switch
/// (ADR-0158).
@Suite("Address book shares and contact settings")
struct AddressBookShareWriteTests {
    private typealias Harness = ContactWriteHarness
    private static let alice = "principal:principals/users/alice"
    private static let staff = "principal:principals/groups/my+staff"

    private func shares(_ f: Harness) async throws -> [AddressBookShareRecord] {
        try await f.store.addressBookShares(addressBookId: f.personal)
    }

    // MARK: - Reading

    @Test func aBookKeepsTheDescriptionTheServerHas() async throws {
        let harness = try await ContactsHarness()
        await harness.transport.stub(
            .propfind && .path("/remote.php/dav"), with: try .fixture("dav-current-user-principal.xml", status: 207))
        await harness.transport.stub(
            .propfind && .pathContains("/principals/users/") && .bodyContains("addressbook-home-set"),
            with: try .fixture("dav-principal-home-sets.xml", status: 207))
        await harness.transport.stub(
            .propfind && .pathSuffix("/addressbooks/users/user") && .bodyContains("addressbook-description"),
            with: try .fixture("dav-addressbook-description-ws66.xml", status: 207))
        try await harness.stubOtherBooksEmpty()
        _ = try await harness.sync().runPass()
        let books = try await harness.store.addressBooks(loginId: harness.loginId)
        #expect(books.map(\.bookDescription) == ["Suppliers & guests"])
    }

    @Test func theRecordedListingHasSharesAndPrivileges() async throws {
        let harness = try await ContactsHarness()
        await harness.transport.stub(
            .propfind && .path("/remote.php/dav"), with: try .fixture("dav-current-user-principal.xml", status: 207))
        await harness.transport.stub(
            .propfind && .pathContains("/principals/users/") && .bodyContains("addressbook-home-set"),
            with: try .fixture("dav-principal-home-sets.xml", status: 207))
        await harness.transport.stub(
            .propfind && .pathSuffix("/addressbooks/users/user") && .bodyContains("<oc:invite/>"),
            with: try .fixture("dav-addressbooks-ws65.xml", status: 207))
        try await harness.stubOtherBooksEmpty()

        _ = try await harness.sync().runPass()

        let books = try await harness.store.addressBooks(loginId: harness.loginId)
        func book(_ name: String) throws -> AddressBookRecord { try #require(books.first { $0.url.contains(name) }) }
        let shared = try await harness.store.addressBookShares(
            addressBookId: try #require(try book("ncmail-ws65-a").id))
        #expect(shared.map(\.displayName) == ["admin", "alice"])
        #expect(shared.map(\.kind) == [.group, .user])
        #expect(shared.map(\.canWrite) == [false, true])
        #expect(shared.allSatisfy { $0.pendingChange == nil })
        #expect(
            try await harness.store.addressBookShares(addressBookId: try #require(try book("/user/contacts/").id))
                .isEmpty)
        // Read-only is not the same as locked: cards may leave Recently contacted, and not Accounts.
        let (recent, system) = (try book("contactsinteraction"), try book("system"))
        #expect(recent.isReadOnly && recent.canRemoveCards)
        #expect(system.isReadOnly && !system.canRemoveCards)
        #expect(!recent.canBeLeft && !system.canBeLeft)
        #expect(try book("ncmail-ws65-a").canRemoveCards)
    }

    // MARK: - Changing

    @Test func sharingShowsAtOnceAndIsSettledWhenSent() async throws {
        let f = try await Harness()
        try await f.contacts.share(f.personal, with: Self.alice, displayName: "Alice", canWrite: false)
        #expect(try await shares(f).map(\.pendingChange) == [.saving])
        // A pass knows nothing of it yet, and must not take it away.
        _ = try await f.sync.runPass()
        #expect(try await shares(f).map(\.displayName) == ["Alice"])

        await f.drainer.drain()
        #expect(await f.server.shares[Harness.personalPath] == [Self.alice: false])
        let row = try #require(try await shares(f).first)
        #expect(row.pendingChange == nil && !row.canWrite && row.kind == .user)

        try await f.contacts.setAccess(row, canWrite: true)
        #expect(try await shares(f).map(\.canWrite) == [true])
        await f.drainer.drain()
        #expect(await f.server.shares[Harness.personalPath] == [Self.alice: true])

        try await f.contacts.unshare(try #require(try await shares(f).first))
        let leaving = try #require(try await shares(f).first)
        #expect(leaving.pendingChange == .removing && leaving.canWrite)
        await f.drainer.drain()
        #expect(await f.server.shares[Harness.personalPath] == [:])
        #expect(try await shares(f).isEmpty)
        #expect(try await f.rows().isEmpty)
    }

    @Test func onlyTheLastChangeOfAShareIsSent() async throws {
        let f = try await Harness()
        try await f.contacts.share(f.personal, with: Self.alice, canWrite: false)
        await f.drainer.drain()
        await f.server.forget()
        try await f.contacts.setAccess(try #require(try await shares(f).first), canWrite: true)
        try await f.contacts.unshare(try #require(try await shares(f).first))
        try await f.contacts.share(f.personal, with: Self.staff, canWrite: true)
        #expect(try await f.work().map(\.kind) == [.addressBookUnshare, .addressBookShare])

        await f.drainer.drain()

        #expect(await f.server.count("POST") == 2)
        #expect(await f.server.shares[Harness.personalPath] == [Self.staff: true])
        #expect(try await shares(f).map(\.kind) == [.group])
    }

    @Test func discardPutsAShareBackAsItWas() async throws {
        let f = try await Harness()
        try await f.contacts.share(f.personal, with: Self.alice, displayName: "Alice", canWrite: false)
        await f.drainer.drain()
        let before = try await shares(f)
        try await f.contacts.setAccess(try #require(before.first), canWrite: true)
        try await f.contacts.unshare(try #require(try await shares(f).first))
        try await f.discard(.addressBookUnshare)
        #expect(try await shares(f) == before)

        try await f.contacts.share(f.personal, with: Self.staff, canWrite: true)
        try await f.discard(.addressBookShare)
        #expect(try await shares(f) == before)
        #expect(try await f.rows().isEmpty)
    }

    /// Answered with 200, and not done.
    @Test func aShareTheServerSkipsIsARefusal() async throws {
        let f = try await Harness()
        let nobody = "principal:principals/users/nobody"
        try await f.contacts.share(f.personal, with: nobody, canWrite: false)
        await f.drainer.drain()
        let problem = try #require(try await f.problems().first)
        #expect(problem.reason == .refused && problem.sharee == nobody && problem.addressBookId == f.personal)
        #expect(try await shares(f).map(\.pendingChange) == [.saving])
        await f.drainer.discard(operationId: problem.id)
        #expect(try await shares(f).isEmpty)
    }

    /// A pass whose listing is from before the share went out, and which ends after it.
    @Test func aPassThatOverlapsAShareDoesNotTakeItAway() async throws {
        let f = try await Harness()
        try await f.contacts.share(f.personal, with: Self.alice, canWrite: false)
        async let reached: Void = f.server.hold("PROPFIND \(Harness.home)")
        await f.server.waitUntilHolding()
        async let pass = f.sync.runPass()
        await reached
        await f.drainer.drain()
        #expect(try await f.rows().isEmpty)
        await f.server.release()
        _ = try await pass
        #expect(try await shares(f).map(\.principal) == [Self.alice])
    }

    @Test func onlyTheOwnerDecidesAboutShares() async throws {
        let f = try await Harness()
        try await makeShared(f)
        await #expect(throws: ContactWriteError.notOwner) {
            try await f.contacts.share(f.work, with: Self.alice, canWrite: false)
        }
        await #expect(throws: ContactWriteError.notOwner) {
            try await f.contacts.share(f.recent, with: Self.alice, canWrite: false)
        }
        await #expect(throws: ContactWriteError.notShared) { try await f.contacts.leave(f.personal) }
    }

    // MARK: - Leaving

    /// Makes `work` a book of somebody else's, in the mirror only.
    private func makeShared(_ f: Harness) async throws {
        var books = try await f.store.addressBooks(loginId: f.loginId)
        for index in books.indices where books[index].id == f.work { books[index].sharedBy = "principals/users/bob" }
        try await f.store.syncAddressBooks(books, loginId: f.loginId)
    }

    @Test func leavingABookTakesItAwayAtOnceAndForGood() async throws {
        let f = try await Harness()
        try await makeShared(f)
        try await f.contacts.leave(f.work)
        #expect(try await f.store.addressBook(id: f.work) == nil)
        _ = try await f.sync.runPass()
        #expect(try await f.store.addressBooks(loginId: f.loginId).allSatisfy { !$0.url.hasSuffix("/work/") })

        await f.drainer.drain()
        #expect(await f.server.writes == ["DELETE \(Harness.workPath)"])
        #expect(try await f.rows().isEmpty)
    }

    @Test func aRefusalToLeaveIsShownAndBringsTheBookBack() async throws {
        let f = try await Harness()
        try await f.seed("bob", in: Harness.workPath)
        try await makeShared(f)
        await f.server.refuse("DELETE", with: 403)
        try await f.contacts.leave(f.work)
        await f.drainer.drain()
        #expect(try await f.problems().map(\.reason) == [.refused])

        try await f.discard(.addressBookDelete)

        let back = try #require(
            try await f.store.addressBooks(loginId: f.loginId).first { $0.url.hasSuffix("/work/") })
        #expect(back.sharedBy == "principals/users/bob")
        _ = try await f.sync.runPass()
        #expect(try await f.store.contacts(addressBookId: try #require(back.id)).count == 1)
    }

    @Test func aNewNameSurvivesAPassBeforeItIsSent() async throws {
        let f = try await Harness()
        try await f.queue.perform(
            .addressBookUpdate(
                DAVWritePayload(
                    loginId: f.loginId, addressBookId: f.personal, href: Harness.personalPath, displayName: "New",
                    before: DAVWriteSnapshot(displayName: "personal"))), loginId: f.loginId)
        _ = try await f.sync.runPass()
        #expect(try await f.store.addressBook(id: f.personal)?.displayName == "New")
    }

    // MARK: - The social picture switch

    private func setting(_ f: Harness) async throws -> Bool? {
        for try await value in ContactWriter.observeUpdatesPicturesFromSocialNetworks(
            loginId: f.loginId, in: f.store)
        {
            return value
        }
        return nil
    }

    @Test func theSwitchIsTheServersAndWaitsInTheQueue() async throws {
        let f = try await Harness()
        // Never set is off, and known.
        #expect(try await setting(f) == false)
        try await f.contacts.setUpdatesPicturesFromSocialNetworks(true, loginId: f.loginId)
        #expect(try await setting(f) == true)
        _ = try await f.sync.runPass()
        #expect(try await setting(f) == true)
        #expect(await f.server.socialSetting == "null")

        await f.drainer.drain()
        #expect(await f.server.socialSetting == "yes")
        #expect(try await f.rows().isEmpty)

        try await f.contacts.setUpdatesPicturesFromSocialNetworks(false, loginId: f.loginId)
        try await f.contacts.setUpdatesPicturesFromSocialNetworks(true, loginId: f.loginId)
        try await f.contacts.setUpdatesPicturesFromSocialNetworks(false, loginId: f.loginId)
        #expect(try await f.work().count == 1)
        try await f.discard(.contactSocialSetting)
        #expect(try await setting(f) == true)
    }

    @Test func aFailingSettingIsRetriedAndCostsThePassNothing() async throws {
        let f = try await Harness()
        await f.server.refuse("GET", with: 500)
        await f.server.refuse("PUT", with: 500)
        try await f.contacts.setUpdatesPicturesFromSocialNetworks(true, loginId: f.loginId)
        await f.drainer.drain()
        #expect(try await f.rows().map(\.attempts) == [1])
        #expect(try await f.sync.runPass().booksListed == 3)
        await f.server.accept("PUT")
        f.clock.advance(by: 60)
        await f.drainer.drain()
        #expect(await f.server.socialSetting == "yes")
    }
}
