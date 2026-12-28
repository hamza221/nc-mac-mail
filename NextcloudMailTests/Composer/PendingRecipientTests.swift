// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailNet
import NCMailStore
import Testing

@testable import NextcloudMail

/// A recipient still being typed is part of the message: a send commits it or stops at it.
@Suite("Composer: sending with a recipient still being typed")
@MainActor
struct PendingRecipientTests {
    let store: MailStore

    init() throws {
        store = try MailStore.inMemory()
    }

    /// No engine runs, so a send that gets through ends in `sendError` and leaves the row.
    private func composer() async throws -> ComposerModel {
        let server = try #require(URL(string: "https://cloud.example.com"))
        let account = try #require(
            try await store.upsert(accounts: [
                AccountWrite(
                    identity: ServerIdentity(serverURL: server, loginName: "me"), remoteId: 1, name: "Me",
                    emailAddress: "me@example.com")
            ]).first)
        let session = ComposerServices(store: store, engine: AccountEngine(store: store, status: AppStatus()))
        let model = ComposerModel(request: .new(accountId: account.id, mailto: nil), session: session)
        await model.load(restoringDraftId: nil)
        model.subject = "Lunch"
        return model
    }

    private func waitForSend(_ model: ComposerModel) async throws {
        for _ in 0..<100 where model.sendError == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(model.sendError != nil)
    }

    @Test(arguments: RecipientKind.allCases)
    func aValidPendingAddressIsCommittedBySending(kind: RecipientKind) async throws {
        let model = try await composer()
        defer { model.discard() }
        #expect(!model.canSend)

        model.setPendingRecipient("Ada <ada@example.com>", in: kind)
        #expect(model.canSend)
        model.requestSend()

        #expect(model.addresses(in: kind) == [ComposerAddress(email: "ada@example.com", label: "Ada")])
        #expect(model.pendingRecipients.isEmpty)
        #expect(model.recipientNeedingFocus == nil)
        try await waitForSend(model)
    }

    @Test(arguments: RecipientKind.allCases)
    func anInvalidPendingAddressStopsEveryWayToSend(kind: RecipientKind) async throws {
        let model = try await composer()
        defer { model.discard() }
        let schedule = Date(timeIntervalSinceNow: 86_400)
        model.to = [ComposerAddress(email: "ada@example.com")]
        model.sendAt = schedule
        // With no subject a send that is not stopped raises the pre-send warning at once.
        model.subject = ""

        for send in [{ model.requestSend() }, { model.requestSendNow() }, { model.requestSend(at: Date()) }] {
            model.setPendingRecipient("bob@", in: kind)
            send()
            #expect(model.recipientNeedingFocus == kind)
            #expect(model.recipientErrors[kind]?.contains(kind.label) == true)
            #expect(model.recipientErrors[kind]?.contains("bob@") == true)
            #expect(model.pendingRecipients[kind] == "bob@")
            #expect(model.pendingWarnings.isEmpty)
            #expect(model.sendAt == schedule)
            model.recipientNeedingFocus = nil
        }

        model.setPendingRecipient("bob@example.com", in: kind)
        #expect(model.recipientErrors.isEmpty)
    }

    @Test func theFirstUnresolvedFieldGetsTheFocusAndTheValidPartIsKept() async throws {
        let model = try await composer()
        defer { model.discard() }
        model.setPendingRecipient("ada@example.com, nobody", in: .cc)
        model.setPendingRecipient("nowhere", in: .bcc)
        model.requestSend()

        #expect(model.recipientNeedingFocus == .cc)
        #expect(model.cc.map(\.email) == ["ada@example.com"])
        #expect(model.pendingRecipients == [.cc: "nobody", .bcc: "nowhere"])
        #expect(Set(model.recipientErrors.keys) == [.cc, .bcc])
    }

    @Test func invalidTextKeepsCcAndBccOpen() async throws {
        let model = try await composer()
        defer { model.discard() }
        model.setPendingRecipient("nobody", in: .bcc)
        #expect(model.showsCcBcc)
        model.toggleCcBcc()
        #expect(model.showsCcBcc)
        #expect(model.recipientNeedingFocus == .bcc)

        model.setPendingRecipient("", in: .bcc)
        model.toggleCcBcc()
        #expect(!model.showsCcBcc)
    }

    @Test func sendNowClearsAFutureDateAndSendKeepsIt() async throws {
        let model = try await composer()
        defer { model.discard() }
        model.to = [ComposerAddress(email: "ada@example.com")]
        model.sendAt = Date(timeIntervalSinceNow: 86_400)

        model.requestSend()
        try await waitForSend(model)
        let id = try #require(model.draftId)
        #expect(model.sendAt != nil)
        #expect(try await store.draft(id: id)?.sendAt != nil)

        model.dismissBanner()
        model.requestSendNow()
        try await waitForSend(model)
        #expect(model.sendAt == nil)
        #expect(try await store.draft(id: id)?.sendAt == nil)
    }
}
