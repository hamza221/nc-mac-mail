// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

@MainActor
@Suite("Quick action editor")
struct QuickActionEditorTests {
    /// A queue that is gone after a number of writes, as when the login's engine stops.
    private final class Engine {
        var writesLeft = Int.max
    }

    private struct Rig {
        let store: MailStore
        let accountId: Int64
        let engine = Engine()
        let model: AccountSettingsModel

        init() async throws {
            let store = try MailStore.inMemory()
            let records = try await store.upsert(accounts: [
                AccountWrite(
                    identity: ServerIdentity(serverURL: "https://cloud.example.com", loginName: "lorelai"),
                    remoteId: 1, name: "Work", emailAddress: "l@example.com")
            ])
            let engine = self.engine
            self.store = store
            accountId = try #require(records.first?.id)
            model = AccountSettingsModel(
                accountId: accountId, store: store,
                services: AccountSettingsServices(
                    queue: { _ in
                        guard engine.writesLeft > 0 else { return nil }
                        engine.writesLeft -= 1
                        return MutationQueue(store: store)
                    },
                    run: { _, _ in .success },
                    searchSharees: { _, _ in }))
        }

        /// The one saved action, as the editor opens it.
        func saved() async throws -> QuickActionDraft {
            let actions = try await store.quickActions(accountId: accountId)
            #expect(actions.count == 1)
            let action = try #require(actions.first)
            let steps = try await store.quickActionSteps(quickActionId: try #require(action.id))
            return QuickActionDraft(action: action, steps: steps)
        }

        func queuedKinds() async throws -> [String] {
            try await store.pendingOperations(accountId: accountId).map(\.kind)
        }
    }

    private static func draft() -> QuickActionDraft {
        QuickActionDraft(
            name: "Tidy",
            steps: [.init(name: QuickActionStep.markAsRead), .init(name: QuickActionStep.markAsFavorite)])
    }

    @Test func aRemovedStepIsDeletedOnSaveAndNotBefore() async throws {
        let rig = try await Rig()
        var draft = Self.draft()
        let created = await rig.model.save(&draft, original: nil)
        #expect(created == nil)
        let original = try await rig.saved()
        let queuedBefore = try await rig.queuedKinds()

        var edited = original
        edited.remove(edited.steps[0].id)
        edited.add(QuickActionStep.markAsImportant)
        // Cancel here leaves both steps and queues nothing.
        let untouched = try await rig.saved().steps.map(\.name)
        #expect(untouched == [QuickActionStep.markAsRead, QuickActionStep.markAsFavorite])
        #expect(try await rig.queuedKinds() == queuedBefore)

        let failure = await rig.model.save(&edited, original: original)
        #expect(failure == nil)
        let saved = try await rig.saved().steps.map(\.name)
        #expect(saved == [QuickActionStep.markAsFavorite, QuickActionStep.markAsImportant])
        // The delete, the kept step's new order, then the new step: the only order the
        // server accepts.
        let queued = Array(try await rig.queuedKinds().dropFirst(queuedBefore.count))
        #expect(queued == ["deleteActionStep", "upsertActionStep", "upsertActionStep"])
    }

    @Test(arguments: 0...2)
    func savingAgainAfterAFailureCreatesNothingTwice(writesBeforeTheFailure: Int) async throws {
        let rig = try await Rig()
        rig.engine.writesLeft = writesBeforeTheFailure
        var draft = Self.draft()
        let failure = await rig.model.save(&draft, original: nil)
        #expect(failure != nil)
        // The sheet reports it; the page's alert would be behind it.
        #expect(rig.model.queueError == nil)
        #expect(draft.name == "Tidy")
        #expect(draft.steps.map(\.name) == [QuickActionStep.markAsRead, QuickActionStep.markAsFavorite])

        rig.engine.writesLeft = .max
        let retried = await rig.model.save(&draft, original: nil)
        #expect(retried == nil)
        let saved = try await rig.saved().steps.map(\.name)
        #expect(saved == [QuickActionStep.markAsRead, QuickActionStep.markAsFavorite])
    }

    @Test func aStepCreatedByAFailedSaveAndThenRemovedIsDeleted() async throws {
        let rig = try await Rig()
        rig.engine.writesLeft = 2
        var draft = Self.draft()
        let failure = await rig.model.save(&draft, original: nil)
        #expect(failure != nil)
        draft.remove(draft.steps[0].id)

        rig.engine.writesLeft = .max
        let retried = await rig.model.save(&draft, original: nil)
        #expect(retried == nil)
        #expect(try await rig.saved().steps.map(\.name) == [QuickActionStep.markAsFavorite])
    }

    @Test func everyStepControlNamesItsStepAndPosition() {
        var draft = Self.draft()
        draft.add(QuickActionStep.markAsRead)
        #expect(draft.label(of: .remove, for: draft.steps[0].id) == "Remove: Mark as read, step 1 of 3")
        #expect(draft.label(of: .remove, for: draft.steps[2].id) == "Remove: Mark as read, step 3 of 3")
        #expect(draft.label(of: .moveUp, for: draft.steps[1].id) == "Move up: Mark as favorite, step 2 of 3")
        draft.move(draft.steps[1].id, by: -1)
        #expect(draft.label(of: .moveDown, for: draft.steps[0].id) == "Move down: Mark as favorite, step 1 of 3")
    }
}
