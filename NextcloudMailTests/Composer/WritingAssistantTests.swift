// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// The composer's side of the AI writing tools (ADR-0255): what is offered, and that the draft
/// changes only when, and only where, the user says so.
@Suite("Writing assistant")
@MainActor
struct WritingAssistantTests {
    let store: MailStore
    let identity = ServerIdentity(serverURL: URL(string: "https://cloud.example.com")!, loginName: "me")

    init() throws {
        store = try MailStore.inMemory()
    }

    private func offer(_ types: [String]) async throws {
        let loginId = try #require(try await store.ensureLogin(identity).id)
        let list = types.map { "\"\($0)\"" }.joined(separator: ",")
        try await store.upsert(
            serverResult: ServerResultRecord(
                loginId: loginId, kind: ServerResultKind.taskTypes.rawValue, key: ServerResultKind.taskTypesKey,
                payloadJSON: "{\"status\":\"ready\",\"data\":{\"types\":[\(list)],\"tones\":[]}}", fetchedAt: 1))
    }

    private func composer(restoring draftId: Int64? = nil) async throws -> ComposerModel {
        let account = try #require(
            try await store.upsert(accounts: [
                AccountWrite(
                    identity: identity, remoteId: 1, name: "Me", emailAddress: "me@example.com",
                    signature: "<p>JANE</p>")
            ]).first)
        _ = try await store.ensureLogin(identity)
        let session = ComposerServices(store: store, engine: AccountEngine(store: store, status: AppStatus()))
        let model = ComposerModel(request: .new(accountId: account.id, mailto: nil), session: session)
        await model.load(restoringDraftId: draftId)
        #expect(model.phase == .editing)
        return model
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(condition())
    }

    /// A composer whose draft has a finished task over `source`.
    private func composer(
        html: String, action: WritingAction, typeId: String, source: String, output: String
    ) async throws -> (ComposerModel, ComposerTextView) {
        let first = try await composer()
        first.document.setHTML(html)
        first.subject = "Report"
        await first.writeNow()
        let draftId = try #require(first.draftId)
        let range = (first.document.storage.string as NSString).range(of: source)
        let row = try await store.insert(
            writingTask: WritingTaskRecord(
                loginId: try #require(try await store.ensureLogin(identity).id), draftId: draftId,
                action: action.rawValue, typeId: typeId, inputJSON: "{}", sourceText: source,
                sourceLocation: action == .compose ? nil : range.location,
                sourceLength: action == .compose ? nil : range.length, customId: "c", createdAt: 1))
        try await store.completeWritingTask(id: try #require(row.id), output: output)
        // As a relaunch does, which is also how a finished task is found again.
        let model = try await composer(restoring: draftId)
        let view = ComposerTextView.make(document: model.document)
        return (model, view)
    }

    @Test func onlyWhatTheServerOffersIsShown() async throws {
        let without = try await composer()
        defer { without.discard() }
        #expect(without.assistant.actions.isEmpty)

        try await offer(["core:text2text:reformulation", "core:text2text"])
        try await wait { without.assistant.actions == [.rewrite, .compose] }
        #expect(!without.assistant.canStart(.rewrite))
        #expect(without.assistant.canStart(.compose))
    }

    @Test func replacingASelectionLeavesTheRestAlone() async throws {
        let (model, view) = try await composer(
            html: "<p><strong>Hello</strong></p><p>i has finish</p><p>Bye</p>", action: .rewrite,
            typeId: "core:text2text:reformulation", source: "i has finish", output: "I finished <b>it</b>")
        defer { model.discard() }
        _ = view
        let before = model.composedBody().html ?? ""
        #expect(before.contains("JANE"))
        #expect(model.assistant.stage == .ready("I finished <b>it</b>"))
        #expect(model.assistant.canApply)
        #expect(model.composedBody().html == before)

        await model.assistant.apply()
        let after = before.replacingOccurrences(of: "i has finish", with: "I finished &lt;b&gt;it&lt;/b&gt;")
        #expect(model.composedBody().html == after)
        #expect(model.isAiGenerated)
        #expect(model.assistant.stage == nil)
    }

    @Test func anEditedSourceIsNotReplaced() async throws {
        let (model, view) = try await composer(
            html: "<p>i has finish</p>", action: .rewrite, typeId: "core:text2text:reformulation",
            source: "i has finish", output: "I finished")
        defer { model.discard() }
        view.insertText("!", replacementRange: NSRange(location: 5, length: 0))
        #expect(!model.assistant.canApply)
        await model.assistant.apply()
        #expect(model.document.plainText() == "i has! finish")
        #expect(!model.isAiGenerated)
    }

    @Test func aListOfCorrectionsCannotReplaceTheText() async throws {
        let (model, view) = try await composer(
            html: "<p>helo</p>", action: .proofread, typeId: "core:text2text:proofread", source: "helo",
            output: "- helo: hello")
        defer { model.discard() }
        _ = view
        #expect(model.assistant.isAdvice)
        #expect(!model.assistant.canApply)
        await model.assistant.apply()
        #expect(model.document.plainText() == "helo")
    }

    @Test func aComposedTextIsInsertedAtTheCaret() async throws {
        let (model, view) = try await composer(
            html: "<p>AB</p>", action: .compose, typeId: "core:text2text", source: "say hi", output: "Hi")
        defer { model.discard() }
        #expect(model.assistant.prompt == "say hi")
        view.setSelectedRange(NSRange(location: 1, length: 0))
        await model.assistant.apply()
        #expect(model.document.plainText() == "AHiB")
        #expect(model.isAiGenerated)
    }

    @Test func cancellingChangesNothingAndEmptiesTheRow() async throws {
        let (model, view) = try await composer(
            html: "<p>i has finish</p>", action: .rewrite, typeId: "core:text2text:reformulation",
            source: "i has finish", output: "I finished")
        defer { model.discard() }
        _ = view
        let id = try #require(model.assistant.task?.id)
        await model.assistant.stop()
        #expect(model.document.plainText() == "i has finish")
        #expect(model.assistant.stage == nil)
        let row = try await store.writingTask(id: id)
        #expect(row?.state == .dismissed)
        #expect(row?.sourceText == "")
        #expect(row?.output == nil)
    }

    @Test func turningOnEncryptionEndsTheTaskAndTheTools() async throws {
        try await offer(["core:text2text:reformulation", "core:text2text"])
        let (model, view) = try await composer(
            html: "<p>i has finish</p>", action: .rewrite, typeId: "core:text2text:reformulation",
            source: "i has finish", output: "I finished")
        defer { model.discard() }
        _ = view
        try await wait { !model.assistant.actions.isEmpty }
        model.smimeEncrypt = true
        #expect(!model.assistant.canApply)
        try await wait { model.assistant.task == nil }
        #expect(model.assistant.actions.allSatisfy { !model.assistant.canStart($0) })
        await model.assistant.start(.rewrite)
        model.assistant.startPrompt()
        #expect(model.assistant.stage == nil)
    }
}
