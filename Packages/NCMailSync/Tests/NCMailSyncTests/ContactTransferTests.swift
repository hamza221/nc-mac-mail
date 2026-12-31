// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailNet
import NCMailStore
import Testing

@testable import NCMailSync

/// Moving a contact to another login: written there first, deleted here only after that (ADR-0153).
@Suite("Moving contacts between logins")
struct ContactTransferTests {
    private typealias Harness = ContactWriteHarness
    private static let ada = Harness.personalPath + "ada.vcf"

    /// Two logins in one mirror.
    private func pair() async throws -> (here: Harness, there: Harness) {
        let here = try await Harness()
        return (here, try await Harness(host: "https://other.example.com", store: here.store))
    }

    @Test func theOriginalGoesOnlyAfterTheCopyArrived() async throws {
        let (here, there) = try await pair()
        let id = try await here.seed()
        try await here.contacts.move([id], to: there.work)
        let moved = try await here.contact(id)
        #expect(moved.addressBookId == there.work && moved.isFavorite)

        // The first login's drainer runs first, and has nothing it may do.
        await here.drainer.drain()
        #expect(await here.server.writes.isEmpty)
        #expect(here.woken.all.contains(there.loginId))

        await there.drainer.drain()
        #expect(await there.server.writes == ["PUT \(moved.href)", "PROPPATCH \(moved.href)"])
        #expect(await there.server.cards[moved.href]?.isFavorite == true)
        #expect(there.woken.all.contains(here.loginId))
        #expect(await here.server.cards[Self.ada] != nil)

        await here.drainer.drain()
        #expect(await here.server.cards.isEmpty)
        for f in [here, there] {
            try await f.expectSettled()
            _ = try await f.sync.runPass()
            try await f.expectSettled()
        }
        #expect(try await here.contact(id).addressBookId == there.work)
    }

    @Test func aRelaunchInBetweenChangesNothing() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ws65-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "mirror.sqlite")
        let here = try await Harness(store: try MailStore(url: url))
        let there = try await Harness(host: "https://other.example.com", store: here.store)
        let id = try await here.seed()
        try await here.contacts.move([id], to: there.work)
        await there.drainer.drain()

        // Quit after the copy arrived and before the original was deleted.
        let reopened = try MailStore(url: url)
        let row = try #require(try await reopened.pendingOperations(loginId: here.loginId).first)
        #expect(OperationPayload.decode(row.payloadJSON).dav?.transfer?.isCopied == true)
        let drainer = OperationDrainer(
            store: reopened, loginId: here.loginId,
            configuration: MutationQueueConfiguration(
                dav: ContactWriteHandler(
                    store: reopened,
                    client: DAVClient(
                        server: try #require(URL(string: "https://cloud.example.com")),
                        credentials: BasicCredentials(loginName: "user", appPassword: "secret"),
                        transport: here.server))))
        await drainer.drain()

        #expect(await here.server.cards.isEmpty)
        #expect(await there.server.cards.count == 1)
        #expect(try await reopened.pendingOperations(loginId: here.loginId).isEmpty)
    }

    /// Refused over there: nothing is deleted here, and either side can take it back.
    @Test(arguments: [true, false])
    func aRefusedCopyLeavesTheOriginal(discardedThere: Bool) async throws {
        let (here, there) = try await pair()
        let id = try await here.seed()
        let before = try await here.contact(id)
        await there.server.write(Harness.card("ada"), at: Harness.workPath + "twin.vcf")
        try await here.contacts.move([id], to: there.work)
        try await there.edit(id, note: "since")

        await there.drainer.drain()
        await here.drainer.drain()
        #expect(try await there.problems().map(\.reason) == [.duplicate])
        #expect(await here.server.writes.isEmpty)

        if discardedThere { try await there.discard(.contactPut) } else { try await here.discard(.contactDelete) }

        var back = try await here.contact(id)
        back.syncedAt = before.syncedAt
        #expect(back == before)
        #expect(try await here.rows().isEmpty)
        #expect(try await there.rows().isEmpty)
        _ = try await here.sync.runPass()
        try await here.expectSettled()
        #expect(await there.server.cards.count == 1)
    }

    @Test func aCopyWhoseAnswerWasLostIsTakenAwayAgain() async throws {
        let (here, there) = try await pair()
        let id = try await here.seed()
        try await here.contacts.move([id], to: there.work)
        await there.server.loseAnswer(to: "PUT")
        await there.drainer.drain()
        #expect(await there.server.cards.count == 1)

        try await here.discard(.contactDelete)
        await there.drainer.drain()

        #expect(await there.server.cards.isEmpty)
        #expect(await here.server.cards.count == 1)
        for f in [here, there] { try await f.expectSettled() }
    }

    /// Whichever half is out, a discard of the other half waits for it: half a move would lose the contact
    /// or keep it twice.
    @Test(arguments: [true, false])
    func nothingIsTakenBackWhileOneHalfIsBeingSent(isCopyOut: Bool) async throws {
        let (here, there) = try await pair()
        let id = try await here.seed()
        try await here.contacts.move([id], to: there.work)
        if !isCopyOut { await there.drainer.drain() }
        let (sender, method) = isCopyOut ? (there, "PUT") : (here, "DELETE")
        async let reached: Void = sender.server.hold(method)
        await sender.server.waitUntilHolding()
        async let drained: Void = sender.drainer.drain()
        await reached

        try await here.discard(.contactDelete)
        #expect(try await here.contact(id).addressBookId == there.work)
        await sender.server.release()
        await drained
        await there.drainer.drain()
        await here.drainer.drain()

        #expect(await here.server.cards.isEmpty)
        #expect(await there.server.cards.count == 1)
        for f in [here, there] {
            _ = try await f.sync.runPass()
            try await f.expectSettled()
        }
    }

    /// The copy does not have what somebody wrote into the original since.
    @Test func anOriginalThatChangedSinceIsNotDeleted() async throws {
        let (here, there) = try await pair()
        let id = try await here.seed()
        try await here.contacts.move([id], to: there.work)
        await here.server.write(Harness.card("ada", note: "from the web"), at: Self.ada)
        await there.drainer.drain()
        await here.drainer.drain()
        #expect(try await here.problems().map(\.reason) == [.changedSinceCopied])

        await here.drainer.retryAll()
        #expect(try await here.problems().map(\.reason) == [.changedSinceCopied])
        try await here.discard(.contactDelete)

        // A card too many, never one too few.
        _ = try await here.sync.runPass()
        #expect(await here.server.cards[Self.ada]?.text.contains("from the web") == true)
        #expect(try await here.contact(id).addressBookId == there.work)
        for f in [here, there] { try await f.expectSettled() }
    }

    /// An edit that was on its way when the card was moved changed only the ETag.
    @Test func ourOwnEditBeforeTheMoveIsNoReasonToKeepTheOriginal() async throws {
        let (here, there) = try await pair()
        let id = try await here.seed()
        try await here.edit(id, note: "two")
        async let reached: Void = here.server.hold("PUT")
        await here.server.waitUntilHolding()
        async let drained: Void = here.drainer.drain()
        await reached
        try await here.contacts.move([id], to: there.work)
        await here.server.release()
        await drained

        await there.drainer.drain()
        await here.drainer.drain()

        #expect(await here.server.cards.isEmpty)
        #expect(await there.server.cards.values.first?.text.contains("two") == true)
        for f in [here, there] { try await f.expectSettled() }
    }

    @Test func anEditOnTheWayGoesWithIt() async throws {
        let (here, there) = try await pair()
        let id = try await here.seed()
        let opened = try await here.contact(id)
        try await here.contacts.move([id], to: there.work)
        // The editor was opened before the move, and still thinks it is in the first login.
        try await here.edit(opened, note: "two")
        #expect(try await here.contacts.move([id], to: here.work).skipped.map(\.reason) == [.stillArriving])
        try await there.contacts.move([id], to: there.personal)

        await there.drainer.drain()
        await here.drainer.drain()

        #expect(await here.server.cards.isEmpty)
        let copy = try #require(await there.server.cards.first)
        #expect(copy.key.hasPrefix(Harness.personalPath) && copy.value.text.contains("two") && copy.value.isFavorite)
        for f in [here, there] { try await f.expectSettled() }
    }

    @Test func aContactDeletedOnTheWayIsDeletedInBothPlaces() async throws {
        let (here, there) = try await pair()
        let id = try await here.seed()
        try await here.contacts.move([id], to: there.work)
        try await there.delete(id)

        // Taking the deletion back takes the move back as well: the contact is where it was.
        try await there.discard(.contactDelete)
        #expect(try await here.store.contact(addressBookId: here.personal, href: Self.ada)?.isFavorite == true)
        #expect(try await here.rows().isEmpty)
        #expect(try await there.rows().isEmpty)

        let again = try #require(try await here.store.contact(addressBookId: here.personal, href: Self.ada)?.id)
        try await here.contacts.move([again], to: there.work)
        try await there.delete(again)
        await there.drainer.drain()
        await here.drainer.drain()

        #expect(await here.server.cards.isEmpty)
        #expect(await there.server.cards.isEmpty)
        for f in [here, there] { try await f.expectSettled() }
    }

    @Test func aLoginThatIsRemovedGivesTheContactBack() async throws {
        let (here, there) = try await pair()
        let id = try await here.seed()
        try await here.contacts.move([id], to: there.work)
        let login = try #require(try await here.store.logins().first { $0.id == there.loginId })
        try await here.store.deleteLogin(login.identity)

        await here.drainer.drain()

        #expect(await here.server.writes.isEmpty)
        #expect(try await here.store.contact(addressBookId: here.personal, href: Self.ada) != nil)
        try await here.expectSettled()
    }
}
