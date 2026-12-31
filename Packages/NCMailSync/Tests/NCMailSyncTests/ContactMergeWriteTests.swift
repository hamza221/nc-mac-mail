// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import Testing

@testable import NCMailSync

/// A merge is an edit of one card and the deletion of another, and the second must not happen without
/// the first (ADR-0276).
@Suite("Contact merges")
struct ContactMergeWriteTests {
    typealias Harness = ContactWriteHarness
    private static let ada = Harness.personalPath + "ada.vcf"
    private static let bob = Harness.workPath + "bob.vcf"

    private static func card(_ record: ContactRecord, note: String) throws -> VCard {
        var card = try #require(try VCardParser.parse(record.vcard).first)
        card.setProperty("NOTE", to: note)
        return card
    }

    /// Merges `other` into `kept`, whose note then says so.
    private static func merge(_ f: Harness, _ other: Int64, into kept: Int64, note: String = "both") async throws {
        let target = try await f.contact(kept)
        try await f.contacts.merge(try await f.contact(other), into: target, as: card(target, note: note))
    }

    @Test func theResultIsSavedBeforeTheOtherIsDeletedAndIsAFavourite() async throws {
        let f = try await Harness()
        let kept = try await f.seed("ada")
        let other = try await f.seed("bob", in: Harness.workPath)
        try await f.store.setContactFavorite(false, contactId: kept)
        try await Self.merge(f, other, into: kept)
        #expect(try await f.store.contact(id: other) == nil)
        #expect(try await f.contact(kept).isFavorite)
        await f.drainer.drain()
        #expect(await f.server.writes == ["PUT \(Self.ada)", "PROPPATCH \(Self.ada)", "DELETE \(Self.bob)"])
        try await f.expectSettled()
    }

    @Test(arguments: [403, 409, 404, 500])
    func aResultTheServerDoesNotTakeKeepsTheOther(status: Int) async throws {
        let f = try await Harness()
        let kept = try await f.seed("ada")
        let other = try await f.seed("bob", in: Harness.workPath)
        await f.server.refuse("PUT", with: status)
        try await Self.merge(f, other, into: kept)
        await f.drainer.drain()
        await f.drainer.retryAll()
        _ = try await f.sync.runPass()
        #expect(await f.server.cards[Self.bob] != nil)
        #expect(await f.server.count("DELETE") == 0)

        try await f.discard(.contactPut)
        #expect(try await f.rows().isEmpty)
        #expect(try await f.contact(kept).vcard.contains("NOTE:one"))
        let back = try #require(try await f.store.contact(addressBookId: f.work, href: Self.bob))
        #expect(back.isFavorite && back.vcard.contains("UID:bob"))
        _ = try await f.sync.runPass()
        try await f.expectSettled()
    }

    @Test func aRefusedResultGoesAfterTryingAgain() async throws {
        let f = try await Harness()
        let kept = try await f.seed("ada")
        let other = try await f.seed("bob", in: Harness.workPath)
        await f.server.refuse("PUT", with: 403)
        try await Self.merge(f, other, into: kept)
        await f.drainer.drain()
        #expect(try await f.problems().map(\.reason) == [.refused])
        await f.server.accept("PUT")
        await f.drainer.retryAll()
        #expect(await f.server.cards.count == 1)
        try await f.expectSettled()
    }

    @Test func anOtherThatChangedOnTheServerIsKept() async throws {
        let f = try await Harness()
        let kept = try await f.seed("ada")
        let other = try await f.seed("bob", in: Harness.workPath)
        try await Self.merge(f, other, into: kept)
        await f.server.write(Harness.card("bob", note: "from the web"), at: Self.bob)
        await f.drainer.drain()
        #expect(try await f.problems().map(\.reason) == [.changedSinceCopied])
        #expect(await f.server.cards[Self.bob]?.text.contains("from the web") == true)
        try await f.discard(.contactDelete)
        _ = try await f.sync.runPass()
        #expect(await f.server.cards[Self.ada]?.text.contains("NOTE:both") == true)
        try await f.expectSettled()
    }

    /// Bob is merged into Ada, and Ada into Cyd, before anything is sent.
    @Test(arguments: [true, false])
    func mergesOfMergesWaitForTheLast(isAccepted: Bool) async throws {
        let f = try await Harness()
        let ada = try await f.seed("ada")
        let bob = try await f.seed("bob", in: Harness.workPath)
        let cyd = try await f.seed("cyd", in: Harness.workPath)
        try await Self.merge(f, bob, into: ada, note: "ada and bob")
        try await Self.merge(f, ada, into: cyd, note: "all three")
        let last = Harness.workPath + "cyd.vcf"
        if !isAccepted { await f.server.refuse("PUT \(last)", with: 403) }
        await f.drainer.drain()
        await f.drainer.drain()
        if isAccepted {
            #expect(await f.server.cards.keys.sorted() == [last])
        } else {
            #expect(await f.server.cards.count == 3)
            try await f.discard(.contactPut)
            _ = try await f.sync.runPass()
        }
        try await f.expectSettled()
    }

    /// The kept card is edited, moved and deleted while the merge waits.
    @Test(arguments: ["edit", "move", "delete", "move and back", "edit, move"])
    func whatFollowsAMergeDoesNotLetItsDeletionPass(next: String) async throws {
        for refused in [true, false] {
            let f = try await Harness()
            let kept = try await f.seed("ada")
            let other = try await f.seed("bob", in: Harness.workPath)
            if next == "edit, move" { try await f.contacts.move([kept], to: f.work) }
            try await Self.merge(f, other, into: kept)
            switch next {
            case "edit": try await f.edit(kept, note: "later")
            case "delete": try await f.delete(kept)
            case "move": try await f.contacts.move([kept], to: f.work)
            case "move and back":
                try await f.contacts.move([kept], to: f.work)
                try await f.contacts.move([kept], to: f.personal)
            default: try await f.edit(kept, note: "later")
            }
            if refused { await f.server.refuse(next == "delete" ? "DELETE \(Self.ada)" : "PUT", with: 403) }
            for _ in 0..<3 { await f.drainer.drain() }
            let isBobThere = await f.server.cards[Self.bob] != nil
            #expect(isBobThere == refused, "\(next), refused: \(refused)")
            if refused { continue }
            try await f.expectSettled()
        }
    }

    @Test func whatHasChangedOrIsReadOnlyIsNotMerged() async throws {
        let f = try await Harness()
        let kept = try await f.seed("ada")
        let other = try await f.seed("bob", in: Harness.workPath)
        let opened = (kept: try await f.contact(kept), other: try await f.contact(other))
        let card = try Self.card(opened.kept, note: "both")
        try await f.edit(other, note: "meanwhile")
        await #expect(throws: ContactWriteError.changed) {
            try await f.contacts.merge(opened.other, into: opened.kept, as: card)
        }
        let recent = try await f.contact(try await f.seed("cyd", in: Harness.recentPath))
        await #expect(throws: ContactWriteError.readOnly) {
            try await f.contacts.merge(opened.kept, into: recent, as: card)
        }
        #expect(try await f.work().count == 1)
    }
}
