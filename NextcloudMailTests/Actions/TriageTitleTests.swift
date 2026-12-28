// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import Testing

@testable import NextcloudMail

/// A toggle's title says what pressing it does, on the very messages it does it to.
@Suite("Triage titles")
@MainActor
struct TriageTitleTests {
    @Test("a toggle names the change it will make, and the title turns with it")
    func titlesFollowTheAction() async throws {
        let mirror = try await TriageMirror.seed()
        let account = try #require(mirror.accounts.first)
        let id = try #require(try await mirror.addMessages(count: 1, account: account).first)
        let context = TriageContext(store: mirror.store)
        let list = MessageListStore(store: mirror.store)
        context.listStore = list
        #expect(context.title(of: .star) == TriageAction.star.title)

        list.selection = [id]
        await context.refreshAvailability()
        #expect(context.title(of: .star) == "Star")
        #expect(context.title(of: .unread) == "Mark as Read")
        #expect(context.title(of: .important) == "Mark as Important")
        #expect(context.title(of: .junk) == "Mark as Junk")

        for action in [TriageAction.star, .unread, .important] { await context.perform(action) }
        #expect(context.title(of: .star) == "Unstar")
        #expect(context.title(of: .unread) == "Mark as Unread")
        #expect(context.title(of: .important) == "Mark as Unimportant")

        await context.perform(.star)
        #expect(try await mirror.message(id)?.isFlagged == false)
        #expect(context.title(of: .star) == "Star")
    }

    @Test("a thread is named after all of its messages, not after the one its row shows")
    func mixedThread() async throws {
        let mirror = try await TriageMirror.seed()
        let account = try #require(mirror.accounts.first)
        let root = "<root@example.invalid>"
        let older = try #require(
            try await mirror.addMessages(count: 1, account: account, threadRootId: root, seen: true).first)
        let newest = try #require(
            try await mirror.addMessages(
                count: 1, account: account, firstRemoteId: 2, threadRootId: root, seen: true, flagged: true
            ).first)
        let context = TriageContext(store: mirror.store)
        let list = MessageListStore(store: mirror.store)
        context.listStore = list
        list.selection = [newest]
        await context.refreshAvailability()
        #expect(context.title(of: .star) == "Star")

        await context.perform(.star)
        #expect(try await mirror.message(older)?.isFlagged == true)
        // The newest message, and so the row, did not change.
        #expect(context.title(of: .star) == "Unstar")
        #expect(await context.toggles(on: [newest])?.title(of: .star) == "Unstar")
    }

    @Test("one press does one thing to a selection from two accounts")
    func twoAccounts() async throws {
        let mirror = try await TriageMirror.seed(accounts: [.all, .all])
        let first = try #require(mirror.accounts.first)
        let second = try #require(mirror.accounts.last)
        let starred = try #require(try await mirror.addMessages(count: 1, account: first, flagged: true).first)
        let plain = try #require(try await mirror.addMessages(count: 1, account: second).first)
        let selection = Selection(messageIds: [starred, plain])
        let actions = MessageActions(store: mirror.store)
        await actions.refreshAvailability(for: selection)
        #expect(actions.selectionToggles?.title(of: .star) == "Star")

        await actions.toggleStar(selection)
        #expect(try await mirror.message(starred)?.isFlagged == true)
        #expect(try await mirror.message(plain)?.isFlagged == true)
    }

    @Test("a right-click outside the selection is named after the rows it landed on")
    func clickOutsideTheSelection() async throws {
        let mirror = try await TriageMirror.seed()
        let account = try #require(mirror.accounts.first)
        let starred = try #require(try await mirror.addMessages(count: 1, account: account, flagged: true).first)
        let plain = try #require(
            try await mirror.addMessages(count: 1, account: account, firstRemoteId: 2).first)
        let context = TriageContext(store: mirror.store)
        let list = MessageListStore(store: mirror.store)
        context.listStore = list
        list.show(.mailbox(account.inboxId), view: .flat)
        #expect(await waitUntil { list.rows.count == 2 })
        list.selection = [starred]
        await context.refreshAvailability()

        #expect(context.title(of: .star) == "Unstar")
        #expect(context.title(of: .star, on: [plain]) == "Star")
        #expect(context.title(of: .star, on: [starred]) == "Unstar")
    }

    @Test("a tag's button says which tag it sets")
    func tagButtons() {
        let tag = TagRecord(id: 1, accountId: 1, remoteId: 1, imapLabel: "$label2", displayName: "Work")
        #expect(TagRules.toggleLabel(of: tag, isSet: false) == "Set tag Work")
        #expect(TagRules.toggleLabel(of: tag, isSet: true) == "Unset tag Work")
    }
}
