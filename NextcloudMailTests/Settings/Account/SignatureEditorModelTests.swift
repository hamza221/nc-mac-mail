// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Testing

@testable import NextcloudMail

/// Whose text wins when the stored signature moves under the editor, and what a save writes.
@Suite("Signature editor")
@MainActor
struct SignatureEditorModelTests {
    private static let rich = AccountEditorMode.rich
    private static let plain = AccountEditorMode.plain

    private func loaded(_ signature: String?, mode: String = rich) -> SignatureEditorModel {
        let editor = SignatureEditorModel()
        editor.load(signature, editorMode: mode)
        return editor
    }

    @Test func aStoredSignatureLoadsAndIsNotAnEdit() {
        let editor = loaded("<p>Jane</p><p>Acme</p>")
        #expect(editor.document.plainText() == "Jane\nAcme")
        #expect(!editor.isEdited)
        #expect(editor.save() == .unchanged)
    }

    @Test func anUnchangedWebSignatureIsNeverRewritten() {
        let editor = loaded("<style>p{color:red}</style><p>Jane</p>")
        #expect(editor.losesContent)
        #expect(editor.save() == .unchanged)
    }

    @Test func clearedTextSavesAsNoSignature() {
        let editor = loaded("<p>Jane</p>")
        editor.document.setHTML("<p></p>")
        #expect(editor.isEdited)
        #expect(editor.save() == .write(nil))
    }

    @Test func aPlainSignatureIsStoredEscaped() {
        let editor = loaded(nil, mode: Self.plain)
        #expect(editor.document.mode == .plain)
        editor.document.setPlainText("Jane <jane@acme.example>\nAcme")
        let html = "<p style=\"margin:0;\">Jane &lt;jane@acme.example&gt;<br>Acme</p>"
        #expect(editor.save() == .write(html))
        #expect(loaded(html, mode: Self.plain).document.plainText() == "Jane <jane@acme.example>\nAcme")
    }

    @Test func aPlainAccountKeepsTheRichEditorForAFormattedSignature() {
        #expect(loaded("<p><strong>Jane</strong></p>", mode: Self.plain).document.mode == .rich)
        #expect(loaded("<p>Jane</p>", mode: Self.plain).document.mode == .plain)
    }

    @Test func loadingAnotherIdentityReusesTheDocument() {
        let editor = loaded("<p><b>Jane</b></p>")
        let document = editor.document
        editor.load("Alias", editorMode: Self.plain)
        #expect(editor.document === document)
        #expect(document.plainText() == "Alias")
        editor.load("<p>Jane</p>", editorMode: Self.rich)
        #expect(document.mode == .rich)
    }

    // MARK: - The store changes underneath

    @Test func anUntouchedEditorFollowsTheStore() {
        let editor = loaded("<p>old</p>")
        editor.storedSignatureChanged(to: "<p>web</p>", editorMode: Self.rich)
        #expect(editor.document.plainText() == "web")
        #expect(!editor.isEdited)
    }

    @Test func unsavedTextIsKeptAndTheChangeAnnounced() {
        let editor = loaded("<p>old</p>")
        editor.document.setPlainText("mine")
        editor.storedSignatureChanged(to: "<p>web</p>", editorMode: Self.rich)
        #expect(editor.document.plainText() == "mine")
        #expect(editor.changedElsewhere)
    }

    @Test func ourOwnSaveIsNotSomeoneElsesChange() {
        let editor = loaded("<p>old</p>")
        editor.document.setPlainText("mine")
        editor.submitted("<p>mine</p>")
        editor.storedSignatureChanged(to: "<p>mine</p>", editorMode: Self.rich)
        editor.saveStateChanged(to: .saved, stored: "<p>mine</p>", editorMode: Self.rich)
        #expect(!editor.isEdited)
        #expect(!editor.changedElsewhere)
        editor.storedSignatureChanged(to: "<p>web</p>", editorMode: Self.rich)
        #expect(editor.document.plainText() == "web")
    }

    /// The revert and the verdict are two observations, so either may arrive first.
    @Test(arguments: [true, false])
    func aRefusedSaveKeepsTheTextForAnotherTry(revertFirst: Bool) {
        let editor = loaded("<p>old</p>")
        editor.document.setPlainText("mine")
        editor.submitted("<p>mine</p>")
        if revertFirst { editor.storedSignatureChanged(to: "<p>old</p>", editorMode: Self.rich) }
        editor.saveStateChanged(to: .failed(message: nil), stored: "<p>old</p>", editorMode: Self.rich)
        if !revertFirst { editor.storedSignatureChanged(to: "<p>old</p>", editorMode: Self.rich) }
        #expect(editor.document.plainText() == "mine")
        #expect(editor.isEdited)
        #expect(!editor.changedElsewhere)
        #expect(editor.save() == .write("<p style=\"margin:0;\">mine</p>"))
    }

    @Test func aRefusedDeletionShowsTheSignatureThatStillExists() {
        let editor = loaded("<p>old</p>")
        editor.submitted(nil)
        #expect(editor.document.plainText().isEmpty)
        editor.saveStateChanged(to: .failed(message: nil), stored: "<p>old</p>", editorMode: Self.rich)
        #expect(editor.document.plainText() == "old")
    }
}
