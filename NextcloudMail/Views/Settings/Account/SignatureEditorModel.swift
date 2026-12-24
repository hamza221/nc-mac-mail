// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import Observation

/// What the Signature page's editor holds, and how that relates to the stored signature.
///
/// The mirror can change under the editor: a refresh brings the web client's edit, and a
/// refused save puts the old signature back. The rules for whose text wins live here
/// ([ADR-0132](../../../../docs/decisions/0132-the-signature-editor-never-loses-text-silently.md)):
/// the user's unsaved text always does, and an untouched editor follows the store.
@Observable
final class SignatureEditorModel {
    /// One document for the page's whole life. Replacing it would leave the text view
    /// drawing the old one's storage.
    let document = EditorDocument(dialect: .web)

    /// The serialised content the size and image warnings read, refreshed by ``measure()``.
    private(set) var current = ""
    /// The stored signature holds something this editor drops, so saving an edit loses it.
    private(set) var losesContent = false
    /// The stored signature changed while the editor held unsaved text.
    private(set) var changedElsewhere = false

    private var loadedRevision = 0
    @ObservationIgnored private var stored = ""
    /// The untouched content as this editor serialises it, which for a web-made signature is
    /// not the same string as `stored`.
    @ObservationIgnored private var baseline: String?
    @ObservationIgnored private var submission: Submission?

    private enum Submission {
        case text
        case deletion
    }

    /// Whether there is anything to save.
    var isEdited: Bool { document.revision != loadedRevision }

    // MARK: - Loading

    /// Shows the stored signature, dropping whatever the editor held.
    ///
    /// A plain-text account gets the plain editor, unless the signature already has images or
    /// formatting: opening it there would strip them on the next save.
    func load(_ signature: String?, editorMode: String?) {
        let signature = signature ?? ""
        let isHTML = SignatureText.isHTML(signature)
        document.setMode(.rich)
        if isHTML {
            document.setHTML(signature)
        } else {
            document.setPlainText(signature)
        }
        if editorMode == AccountEditorMode.plain, !document.hasFormatting {
            document.disableFormatting()
        }
        stored = signature
        current = signature
        baseline = serialized()
        losesContent = isHTML && WebMarkupImporter.losesContent(signature)
        changedElsewhere = false
        submission = nil
        loadedRevision = document.revision
    }

    /// The mirror's signature changed. A save in flight owns the editor until it settles: the
    /// change is either our own write, or the revert of a refused one.
    func storedSignatureChanged(to signature: String?, editorMode: String?) {
        guard submission == nil, (signature ?? "") != stored else { return }
        if isEdited {
            changedElsewhere = true
        } else {
            load(signature, editorMode: editorMode)
        }
    }

    // MARK: - Saving

    enum Save: Equatable {
        /// Nothing differs from what is stored, so the stored markup stays exactly as it is.
        case unchanged
        case write(String?)
    }

    func save() -> Save {
        let value = serialized()
        return value == baseline ? .unchanged : .write(value)
    }

    /// The write was queued; the editor now shows what was sent.
    func submitted(_ value: String?) {
        if value == nil { document.setHTML("") }
        submission = value == nil ? .deletion : .text
        stored = value ?? ""
        current = stored
        baseline = serialized()
        losesContent = false
        changedElsewhere = false
        loadedRevision = document.revision
    }

    /// The queue settled. After a refusal the text stays and counts as unsaved again, so it
    /// can be corrected or retried; a refused deletion shows the signature that still exists.
    func saveStateChanged(to state: SignatureSaveState, stored signature: String?, editorMode: String?) {
        guard let submission else { return }
        switch state {
        case .idle, .pending: break
        case .saved: self.submission = nil
        case .failed:
            self.submission = nil
            switch submission {
            case .deletion: load(signature, editorMode: editorMode)
            case .text:
                stored = signature ?? ""
                baseline = nil
                loadedRevision = -1
            }
        }
    }

    /// Always HTML, as the web client stores it: a plain signature kept as raw text would
    /// read `Jane <jane@example.com>` back as markup.
    private func serialized() -> String? {
        let html: String
        switch document.mode {
        case .rich: html = document.html()
        case .plain:
            html =
                "<p style=\"margin:0;\">\(QuoteBlock.escape(document.plainText()).replacingOccurrences(of: "\n", with: "<br>"))</p>"
        }
        return SignatureText.isBlank(html) ? nil : html
    }

    /// Serialising a signature with an embedded image is not free, so the page calls this
    /// after a pause in typing rather than on every keystroke.
    func measure() {
        current = serialized() ?? ""
    }

    // MARK: - Pasted files

    /// A signature has no attachments, so a pasted or dropped image goes into the text.
    func insert(_ dropped: EditorDroppedFile) {
        guard document.mode == .rich else { return }
        switch dropped {
        case .url(let url): document.insertImage(at: url)
        case .data(let data, _): document.insertImage(data: data)
        }
    }
}
