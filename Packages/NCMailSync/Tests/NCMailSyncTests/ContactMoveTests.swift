// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Testing

@testable import NCMailSync

/// Moving contacts within one login (ADR-0153), in every order with edits and deletions, with answers
/// that get lost and with sync passes in between.
@Suite("Moving contacts")
struct ContactMoveTests {
    private typealias Harness = ContactWriteHarness
    private static let ada = Harness.personalPath + "ada.vcf"

    // MARK: - One move

    @Test func aMoveKeepsTheRowTheFavouriteAndTheETag() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        let before = try await f.contact(id)

        let result = try await f.contacts.move([id], to: f.work)

        #expect(result == ContactMoveResult(moved: [id], skipped: []))
        let moved = try await f.contact(id)
        #expect(moved.addressBookId == f.work && moved.href.hasPrefix(Harness.workPath))
        #expect(moved.isFavorite && moved.vcard == before.vcard)
        #expect(await f.server.log.isEmpty)

        await f.drainer.drain()

        #expect(await f.server.writes == ["MOVE \(Self.ada)"])
        #expect(await f.server.header("If-Match", ofLast: "MOVE") == before.etag)
        #expect(await f.server.header("Overwrite", ofLast: "MOVE") == "F")
        #expect(await f.server.cards[moved.href]?.isFavorite == true)
        try await f.expectSettled()
        _ = try await f.sync.runPass()
        #expect(try await f.contact(id) == moved)
        try await f.expectSettled()
    }

    @Test func aStaleETagIsFetchedOnceAndTheNewerCardIsMoved() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        await f.server.write(Harness.card("ada", note: "from the web"), at: Self.ada)

        try await f.contacts.move([id], to: f.work)
        await f.drainer.drain()

        #expect(await f.server.count("MOVE") == 2)
        #expect(try await f.contact(id).vcard.contains("from the web"))
        try await f.expectSettled()
    }

    @Test func aSecond412WaitsForTheUser() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        await f.server.refuse("MOVE", with: 412)
        try await f.contacts.move([id], to: f.work)

        await f.drainer.drain()

        #expect(await f.server.count("MOVE") == 2)
        #expect(try await f.problems().map(\.reason) == [.changedAgain])
        #expect(await f.drainer.summary().failing == 1)
        await f.server.accept("MOVE")
        await f.drainer.drain()
        #expect(await f.server.count("MOVE") == 2)
        await f.drainer.retryAll()
        try await f.expectSettled()
    }

    @Test func aBookThatHasTheContactParksTheMoveAndMovingItElsewhereSolvesIt() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        // Not mirrored yet, or the move would not have been queued.
        await f.server.write(Harness.card("ada"), at: Harness.workPath + "twin.vcf")
        try await f.contacts.move([id], to: f.work)

        await f.drainer.drain()

        let problem = try #require(try await f.problems().first)
        #expect(problem.reason == .duplicate && problem.kind == .contactMove)
        #expect(problem.contactId == id && problem.addressBookId == f.work)
        #expect(await f.server.cards[Self.ada] != nil)

        // Back home: nothing is left to do, and nothing is refused.
        try await f.contacts.move([id], to: f.personal)
        #expect(try await f.contact(id).href == Self.ada)
        await f.drainer.drain()
        #expect(await f.server.count("MOVE") == 1)
        #expect(try await f.rows().isEmpty)
        _ = try await f.sync.runPass()
        try await f.expectSettled()
    }

    @Test func aMissingAddressBookIsARefusal() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        try await f.contacts.move([id], to: f.work)
        await f.server.removeBook(Harness.workPath)

        await f.drainer.drain()

        #expect(try await f.problems().map(\.reason) == [.refused])
        try await f.discard(.contactMove)
        #expect(try await f.contact(id).href == Self.ada)
        _ = try await f.sync.runPass()
        try await f.expectSettled()
    }

    @Test func aLostAnswerIsNoSecondMove() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        try await f.contacts.move([id], to: f.work)
        await f.server.loseAnswer(to: "MOVE")
        await f.drainer.drain()
        #expect(try await f.rows().map(\.attempts) == [1])

        f.clock.advance(by: 60)
        await f.drainer.drain()

        #expect(await f.server.cards.count == 1)
        try await f.expectSettled()
    }

    @Test func aContactThatIsGoneIsNotMoved() async throws {
        let f = try await Harness()
        let (gone, edited) = (try await f.seed(), try await f.seed("bob"))
        try await f.contacts.move([gone, edited], to: f.work)
        try await f.edit(edited, note: "still wanted")
        await f.server.remove(Self.ada)
        await f.server.remove(Harness.personalPath + "bob.vcf")

        await f.drainer.drain()

        #expect(try await f.store.contact(id: gone) == nil)
        // An edit of a card that was deleted elsewhere creates it again, as without a move.
        #expect(try await f.contact(edited).vcard.contains("still wanted"))
        #expect(await f.server.cards.keys.allSatisfy { $0.hasPrefix(Harness.workPath) })
        try await f.expectSettled()
    }

    // MARK: - Which may move

    @Test func aSelectionMovesWhatItCanAndSaysWhatStayed() async throws {
        let f = try await Harness()
        let ids = [try await f.seed("a"), try await f.seed("b", in: Harness.workPath), try await f.seed("c")]
        let recent = try await f.seed("r", in: Harness.recentPath)
        await f.server.write(Harness.card("c"), at: Harness.workPath + "c.vcf")
        _ = try await f.sync.runPass()
        #expect(try await f.store.addressBook(id: f.recent)?.isReadOnly == true)

        let result = try await f.contacts.move(ids + [recent, 999], to: f.work)

        #expect(result.moved == [ids[0], recent])
        #expect(
            result.skipped == [
                .init(contactId: ids[1], reason: .alreadyThere), .init(contactId: ids[2], reason: .duplicate),
                .init(contactId: 999, reason: .gone),
            ])
        await #expect(throws: ContactWriteError.readOnly) { try await f.contacts.move(ids, to: f.recent) }
    }

    @Test func aBookThatLetsNoCardOutKeepsThem() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        var books = try await f.store.addressBooks(loginId: f.loginId)
        for index in books.indices { books[index].canRemoveCards = false }
        try await f.store.syncAddressBooks(books, loginId: f.loginId)

        let result = try await f.contacts.move([id], to: f.work)

        #expect(result.moved.isEmpty && result.skipped.map(\.reason) == [.cannotBeRemoved])
        #expect(try await f.rows().isEmpty)
    }

    // MARK: - Orders

    enum Step: CaseIterable { case edit, moveToWork, moveBack, delete }

    /// Every order of up to four steps ends the same on the server as here, sent at once, one by one with
    /// a pass after each, or with every first answer lost.
    @Test(arguments: [
        [Step.edit, .moveToWork], [.moveToWork, .edit], [.moveToWork, .moveBack], [.moveToWork, .delete],
        [.edit, .moveToWork, .edit], [.moveToWork, .edit, .moveBack], [.moveToWork, .edit, .moveBack, .edit],
        [.moveToWork, .moveBack, .moveToWork], [.edit, .moveToWork, .delete], [.moveToWork, .moveBack, .delete],
        [.moveToWork, .edit, .delete], [.edit, .moveToWork, .moveBack, .moveToWork],
    ])
    func everyOrderEndsTheSameOnBothSides(_ steps: [Step]) async throws {
        enum Way: CaseIterable { case atOnce, eachWithAPass, lostAnswers, passesWhileWaiting }
        for way in Way.allCases {
            let f = try await Harness()
            let id = try await f.seed()
            var expected: (book: String, note: String)? = (Harness.personalPath, "one")
            for (index, step) in steps.enumerated() {
                switch step {
                case .edit:
                    try await f.edit(id, note: "edit \(index)")
                    expected?.note = "edit \(index)"
                case .moveToWork:
                    try await f.contacts.move([id], to: f.work)
                    expected?.book = Harness.workPath
                case .moveBack:
                    try await f.contacts.move([id], to: f.personal)
                    expected?.book = Harness.personalPath
                case .delete:
                    try await f.delete(id)
                    expected = nil
                }
                switch way {
                case .atOnce: break
                case .eachWithAPass:
                    await f.drainer.drain()
                    _ = try await f.sync.runPass()
                case .lostAnswers:
                    for method in ["PUT", "MOVE", "DELETE"] { await f.server.loseAnswer(to: method) }
                    await f.drainer.drain()
                    f.clock.advance(by: 1000)
                case .passesWhileWaiting:
                    _ = try await f.sync.runPass()
                }
                // What the user sees never depends on the server.
                let row = try await f.store.contact(id: id)
                #expect((row != nil) == (expected != nil), "\(way) \(steps)")
                if let expected, let row {
                    #expect(row.href.hasPrefix(expected.book) && row.vcard.contains(expected.note), "\(way) \(steps)")
                    #expect(row.isFavorite, "\(way) \(steps)")
                }
            }
            for _ in 0..<4 {
                await f.drainer.drain()
                f.clock.advance(by: 1000)
            }

            let cards = await f.server.cards
            #expect(cards.count == (expected == nil ? 0 : 1), "\(way) \(steps)")
            if let expected, let card = cards.first {
                #expect(card.key.hasPrefix(expected.book) && card.value.text.contains(expected.note), "\(way) \(steps)")
                #expect(card.value.isFavorite, "\(way) \(steps)")
            }
            try await f.expectSettled()
            _ = try await f.sync.runPass()
            try await f.expectSettled()
            #expect(try await f.store.contact(id: id)?.id == (expected == nil ? nil : id), "\(way) \(steps)")
        }
    }

    @Test func movesBecomeOneAndEditsOne() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        try await f.edit(id, note: "two")
        try await f.contacts.move([id], to: f.work)
        try await f.edit(id, note: "three")
        #expect(try await f.work().map(\.kind) == [.contactPut, .contactMove])

        await f.drainer.drain()

        #expect(await f.server.writes == ["PUT \(Self.ada)", "MOVE \(Self.ada)"])
        // The ETag of the edit that went before, so the server does not have to refuse once.
        #expect(await f.server.count("REPORT") == 0)
        try await f.expectSettled()
    }

    @Test func anEditInAnEditorFromBeforeTheMoveGoesToTheNewAddress() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        let opened = try await f.contact(id)
        try await f.contacts.move([id], to: f.work)
        await f.drainer.drain()

        try await f.edit(opened, note: "late")
        await f.drainer.drain()

        #expect(await f.server.cards.count == 1)
        #expect(await f.server.cards[try await f.contact(id).href]?.text.contains("late") == true)
        try await f.expectSettled()
    }

    /// The move took over the newer version's ETag. The editor's text is still from before that version.
    @Test func anEditorFromBeforeTheMoveKeepsWhatSomebodyElseChanged() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        let opened = try await f.contact(id)
        let theirs = opened.vcard.replacingOccurrences(of: "END:VCARD", with: "TITLE:Theirs\r\nEND:VCARD")
        await f.server.write(theirs, at: opened.href)
        try await f.contacts.move([id], to: f.work)
        await f.drainer.drain()

        try await f.edit(opened, note: "late")
        await f.drainer.drain()

        let text = try #require(await f.server.cards[try await f.contact(id).href]?.text)
        #expect(text.contains("late"))
        #expect(text.contains("TITLE:Theirs"))
        try await f.expectSettled()
    }

    /// The server gave no ETag, or not one that is known here.
    @Test func anEditWithoutAnETagKeepsWhatSomebodyElseChanged() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        var opened = try await f.contact(id)
        opened.etag = nil
        let theirs = opened.vcard.replacingOccurrences(of: "END:VCARD", with: "TITLE:Theirs\r\nEND:VCARD")
        await f.server.write(theirs, at: opened.href)

        try await f.edit(opened, note: "mine")
        await f.drainer.drain()

        let text = try #require(await f.server.cards[opened.href]?.text)
        #expect(text.contains("mine"))
        #expect(text.contains("TITLE:Theirs"))
        #expect(try await f.rows().isEmpty)
    }

    /// Queued in the same instant: the edit was built before the move was, and stored after it.
    @Test func anEditThatCrossesTheMoveIsStillThatContact() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        let opened = try await f.contact(id)
        try await f.edit(id, note: "late")
        var row = try #require(try await f.rows().first)
        try await f.store.finish(ids: [try #require(row.id)], applying: [])
        try await f.contacts.move([id], to: f.work)
        row.id = nil
        try await f.store.enqueue([row], applying: [])
        #expect(OperationPayload.decode(row.payloadJSON).dav?.href == opened.href)
        #expect(try await f.work().last?.payload.addressBookId == f.work)
        // The move goes, and the app quits before the edit does.
        await f.server.refuse("PUT", with: 500)
        await f.drainer.drain()
        await f.server.accept("PUT")
        f.clock.advance(by: 60)
        await f.drainer.drain()

        #expect(await f.server.cards.count == 1)
        #expect(await f.server.cards.values.first?.text.contains("late") == true)
        #expect(await f.server.cards.keys.first?.hasPrefix(Harness.workPath) == true)
        #expect(try await f.rows().isEmpty)
    }

    /// Switched off while the request was out. The attempt was cancelled, and the server had it.
    @Test func aCancelledMoveIsTakenBackOnTheServerToo() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        try await f.contacts.move([id], to: f.work)
        async let reached: Void = f.server.hold("MOVE")
        await f.server.waitUntilHolding()
        let drain = Task { await f.drainer.drain() }
        await reached
        drain.cancel()
        await f.server.loseAnswer(to: "MOVE")
        await f.server.release()
        await drain.value
        #expect(await f.server.cards.keys.first?.hasPrefix(Harness.workPath) == true)

        try await f.discard(.contactMove)
        await f.drainer.drain()

        #expect(await f.server.cards.keys.sorted() == [Self.ada])
        _ = try await f.sync.runPass()
        try await f.expectSettled()
    }

    @Test func aMoveWaitsForAnEditThatFailed() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        try await f.edit(id, note: "two")
        try await f.contacts.move([id], to: f.work)
        await f.server.refuse("PUT", with: 500)

        await f.drainer.drain()
        #expect(await f.server.count("MOVE") == 0)

        await f.server.accept("PUT")
        f.clock.advance(by: 60)
        await f.drainer.drain()
        try await f.expectSettled()
    }

    /// The two moves are sent as one, and the row of the edit between them still names the stop.
    @Test func anEditBetweenTwoMovesFollowsThemAfterARelaunch() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        try await f.queue.perform(
            .addressBookCreate(
                DAVWritePayload(
                    loginId: f.loginId, href: Harness.home + "third/", displayName: "Third",
                    before: DAVWriteSnapshot(existed: false))), loginId: f.loginId)
        let third = try #require(
            try await f.store.addressBooks(loginId: f.loginId).first { $0.url.hasSuffix("/third/") }?.id)
        try await f.contacts.move([id], to: f.work)
        try await f.edit(id, note: "between")
        try await f.contacts.move([id], to: third)
        await f.server.refuse("PUT", with: 500)

        await f.drainer.drain()

        #expect(await f.server.count("MOVE") == 1)
        let left = try #require(try await f.rows().first)
        let address = try await f.contact(id).href
        #expect(OperationPayload.decode(left.payloadJSON).dav?.href == address)
        #expect(OperationPayload.decode(left.payloadJSON).dav?.addressBookId == third)
        await f.server.accept("PUT")
        f.clock.advance(by: 60)
        await f.drainer.drain()
        try await f.expectSettled()
    }

    @Test func aNewContactIsCreatedAndThenMoved() async throws {
        let f = try await Harness()
        let card = try #require(try VCardParser.parse(Harness.card("new")).first)
        let href = Harness.personalPath + "new.vcf"
        try await f.queue.perform(
            .contactPut(
                ContactWriteHandler.putPayload(
                    loginId: f.loginId, addressBookId: f.personal, existing: nil, card: card, newHref: href)),
            loginId: f.loginId)
        let id = try #require(try await f.store.contact(addressBookId: f.personal, href: href)?.id)
        try await f.contacts.move([id], to: f.work)

        await f.drainer.drain()

        #expect(await f.server.writes == ["PUT \(href)", "MOVE \(href)"])
        #expect(try await f.contact(id).etag != nil)
        try await f.expectSettled()
    }

    @Test func aBookIsCreatedBeforeAndDeletedAfterTheCardsThatNeedIt() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        await f.server.refuse("MKCOL", with: 500)
        try await f.queue.perform(
            .addressBookCreate(
                DAVWritePayload(
                    loginId: f.loginId, href: Harness.home + "third/", displayName: "Third",
                    before: DAVWriteSnapshot(existed: false))), loginId: f.loginId)
        let third = try #require(
            try await f.store.addressBooks(loginId: f.loginId).first { $0.url.hasSuffix("/third/") }?.id)
        try await f.contacts.move([id], to: third)
        try await f.queue.perform(
            .addressBookDelete(
                DAVWritePayload(loginId: f.loginId, addressBookId: f.personal, href: Harness.personalPath)),
            loginId: f.loginId)

        await f.drainer.drain()
        // The book the card is still in must not go first, and a pass must neither bring it back nor take
        // away the one the server has not heard of.
        #expect(await f.server.writes == ["MKCOL \(Harness.home)third/"])
        _ = try await f.sync.runPass()
        #expect(try await f.contact(id).addressBookId == third)
        #expect(try await f.store.addressBook(id: f.personal) == nil)

        await f.server.accept("MKCOL")
        f.clock.advance(by: 60)
        await f.drainer.drain()
        #expect(await f.server.cards.count == 1)
        try await f.expectSettled()
    }

    // MARK: - Discard

    @Test func discardingAnEditLeavesTheMove() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        try await f.edit(id, note: "two")
        try await f.contacts.move([id], to: f.work)

        try await f.discard(.contactPut)

        let row = try await f.contact(id)
        #expect(row.addressBookId == f.work && row.vcard.contains("one"))
        #expect(try await f.work().map(\.kind) == [.contactMove])
        await f.drainer.drain()
        try await f.expectSettled()
    }

    @Test func discardingAMoveLeavesTheEditWhereTheContactIs() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        try await f.contacts.move([id], to: f.work)
        try await f.edit(id, note: "two")

        try await f.discard(.contactMove)

        let row = try await f.contact(id)
        #expect(row.href == Self.ada && row.vcard.contains("two") && row.isFavorite)
        await f.drainer.drain()
        #expect(await f.server.writes == ["PUT \(Self.ada)"])
        try await f.expectSettled()
    }

    @Test func discardingTwoMovesGoesBackToTheStart() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        try await f.contacts.move([id], to: f.work)
        try await f.contacts.move([id], to: f.personal)
        try await f.contacts.move([id], to: f.work)
        try await f.discard(.contactMove)
        #expect(try await f.contact(id).href == Self.ada)
        #expect(try await f.rows().isEmpty)
    }

    @Test func discardingADeletionBringsBackWhatWasThereFirst() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        let before = try await f.contact(id)
        try await f.contacts.move([id], to: f.work)
        try await f.edit(id, note: "two")
        try await f.delete(id)
        #expect(try await f.work().map(\.kind) == [.contactDelete])

        try await f.discard(.contactDelete)

        var back = try #require(try await f.store.contact(addressBookId: f.personal, href: Self.ada))
        back.id = before.id
        back.syncedAt = before.syncedAt
        #expect(back == before)
        #expect(try await f.rows().isEmpty)
        await f.drainer.drain()
        #expect(await f.server.writes.isEmpty)
    }

    /// The server did it and the answer was lost. The user throws it away, so it is moved back there,
    /// before the edit that was made since.
    @Test(arguments: [false, true])
    func discardingAMoveThatArrivedMovesTheContactBack(edited: Bool) async throws {
        let f = try await Harness()
        let id = try await f.seed()
        try await f.contacts.move([id], to: f.work)
        await f.server.loseAnswer(to: "MOVE")
        await f.drainer.drain()
        if edited { try await f.edit(id, note: "two") }

        try await f.discard(.contactMove)
        #expect(try await f.contact(id).href == Self.ada)
        _ = try await f.sync.runPass()
        #expect(try await f.contact(id).href == Self.ada)
        await f.drainer.drain()

        #expect(await f.server.cards.keys.sorted() == [Self.ada])
        #expect(await f.server.cards[Self.ada]?.text.contains(edited ? "two" : "one") == true)
        try await f.expectSettled()
    }

    @Test func discardingACreationTakesItsMoveAlong() async throws {
        let f = try await Harness()
        let copy = try #require(try await f.contacts.clone(try await f.seed(), into: f.personal))
        try await f.contacts.move([copy], to: f.work)
        try await f.discard(.contactPut)
        #expect(try await f.store.contact(id: copy) == nil)
        #expect(try await f.rows().isEmpty)
    }

    /// While a write is waiting a pass leaves its card alone. After a discard it has to ask again.
    @Test func aPassAfterADiscardBringsWhatChangedMeanwhile() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        try await f.contacts.move([id], to: f.work)
        await f.server.write(Harness.card("ada", note: "from the web"), at: Self.ada)
        _ = try await f.sync.runPass()
        #expect(try await f.contact(id).vcard.contains("one"))

        try await f.discard(.contactMove)
        _ = try await f.sync.runPass()

        #expect(try await f.contact(id).vcard.contains("from the web"))
        try await f.expectSettled()
    }

    // MARK: - A pass in the middle

    @Test func aPassThatIsReadingWhileTheContactMovesLeavesItAlone() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        await f.server.write(Harness.card("ada", note: "from the web"), at: Self.ada)
        async let reached: Void = f.server.hold("REPORT \(Harness.personalPath)")
        await f.server.waitUntilHolding()
        async let pass = f.sync.runPass()
        await reached

        // The list is on its way back when the user moves the card.
        try await f.contacts.move([id], to: f.work)
        await f.server.release()
        _ = try await pass

        #expect(try await f.store.contacts(addressBookId: f.personal).isEmpty)
        #expect(try await f.contact(id).addressBookId == f.work)
        await f.drainer.drain()
        try await f.expectSettled()
    }

    @Test func aPassWhileTheMoveIsOnItsWayLeavesOneContact() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        try await f.contacts.move([id], to: f.work)
        async let reached: Void = f.server.hold("MOVE")
        await f.server.waitUntilHolding()
        async let drained: Void = f.drainer.drain()
        await reached
        // The server has moved it, and the queue does not know yet.
        _ = try await f.sync.runPass()
        #expect(try await f.contact(id).addressBookId == f.work)
        #expect(try await f.store.contacts(addressBookId: f.work).count == 1)
        await f.server.release()
        await drained

        _ = try await f.sync.runPass()
        #expect(try await f.contact(id).addressBookId == f.work)
        try await f.expectSettled()
    }

    // MARK: - Clone

    @Test func aCloneIsAnotherContact() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        let copy = try #require(
            try await f.contacts.clone(id, into: f.personal, now: Date(timeIntervalSince1970: 0)))
        let (one, other) = (try await f.contact(id), try await f.contact(copy))
        #expect(other.uid != nil && other.uid != one.uid && !other.isFavorite)
        #expect(other.vcard.contains("REV:19700101T000000Z"))
        #expect(
            ContactMerge.editedProperties(
                from: try VCardParser.parse(one.vcard).first,
                to: try #require(try VCardParser.parse(other.vcard).first)) == ["UID"])

        await f.drainer.drain()

        #expect(await f.server.cards.count == 2)
        try await f.expectSettled()
        await #expect(throws: ContactWriteError.readOnly) { try await f.contacts.clone(id, into: f.recent) }
    }

    // MARK: - Rows of an earlier version

    @Test func rowsFromBeforeStillDecodeAndGo() async throws {
        let f = try await Harness()
        let id = try await f.seed()
        let etag = try #require(try await f.contact(id).etag).replacingOccurrences(of: "\"", with: "\\\"")
        let old = """
            {"dav":{"addressBookId":\(f.personal),"before":{"body":"old","etag":"\(etag)","existed":true,\
            "isFavorite":true},"contactId":\(id),"editedProperties":[],"etag":"\(etag)","href":"\(Self.ada)",\
            "loginId":\(f.loginId)},"before":{"flags":{},"mailboxIds":[],"messageIds":[]},"erases":false,"flags":{}}
            """
        let share = """
            {"dav":{"addressBookId":\(f.personal),"before":{"existed":true},"editedProperties":[],\
            "href":"\(Harness.personalPath)","loginId":\(f.loginId),"sharee":"principal:principals/users/bob",\
            "shareReadOnly":true},"before":{"flags":{},"mailboxIds":[],"messageIds":[]},"erases":false,"flags":{}}
            """
        try await f.store.enqueue(
            [("contactDelete", old), ("addressBookShare", share)].map {
                PendingOperationRecord(
                    kind: $0.0, loginId: f.loginId, payloadJSON: $0.1, createdAt: 1, baseSyncedAt: 1)
            }, applying: [])
        #expect(try await f.work().map(\.kind) == [.contactDelete, .addressBookShare])

        await f.drainer.drain()

        #expect(try await f.rows().isEmpty)
        #expect(await f.server.cards.isEmpty)
        #expect(await f.server.shares[Harness.personalPath] == ["principal:principals/users/bob": false])
    }
}
