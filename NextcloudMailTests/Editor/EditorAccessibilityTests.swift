// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Testing

@testable import NextcloudMail

/// Source edits reaching the owner, undo availability, image descriptions and the spoken
/// state of the toolbar.
@Suite("Editor accessibility")
@MainActor
struct EditorAccessibilityTests {
    nonisolated private static let png =
        "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="

    /// The coordinator is the view's delegate and has to be kept alive with it.
    @MainActor private struct Editor {
        let document: EditorDocument
        let view: ComposerTextView
        let coordinator: RichTextEditor.Coordinator

        init(html: String = "", dialect: EditorDialect = .canonical) {
            document = EditorDocument(dialect: dialect)
            view = ComposerTextView.make(document: document)
            coordinator = RichTextEditor.Coordinator(document: document)
            view.delegate = coordinator
            if !html.isEmpty { document.setHTML(html) }
        }

        func selectImage(at location: Int = 0) {
            view.setSelectedRange(NSRange(location: location, length: 1))
            document.refreshSelectionState()
        }
    }

    // MARK: - HTML source

    @Test("each source edit reaches the storage's observers with the new text already in the output")
    func sourceEditsAreAnnounced() {
        @MainActor final class Seen { var html: [String] = [] }
        for initial in ["", "<p>old</p>"] {
            let document = EditorDocument()
            if !initial.isEmpty { document.setHTML(initial) }
            let revision = document.revision
            let seen = Seen()
            // How the composer learns that there is something to save.
            let observer = NotificationCenter.default.addObserver(
                forName: NSTextStorage.didProcessEditingNotification, object: document.storage, queue: .main
            ) { [weak document] _ in
                MainActor.assumeIsolated { seen.html.append(document?.html() ?? "") }
            }
            defer { NotificationCenter.default.removeObserver(observer) }

            document.sourceDidChange(to: "<p>one</p>")
            document.sourceDidChange(to: "<p>one <b>two</b></p>")
            #expect(seen.html == ["<p>one</p>", "<p>one <strong>two</strong></p>"])
            #expect(document.revision == revision + 2)
            #expect(document.plainText() == "one two")
        }
    }

    // MARK: - Undo availability

    @Test("an empty or freshly loaded document has nothing to undo; typing does")
    func undoAvailability() {
        let editor = Editor()
        #expect(!editor.document.canUndo && !editor.document.canRedo)
        editor.document.setHTML("<p>loaded</p>")
        #expect(!editor.document.canUndo && !editor.document.canRedo)

        editor.view.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        #expect(editor.document.canUndo && !editor.document.canRedo)
        // From the Edit menu, which asks the text view rather than the document.
        editor.view.undoManager?.undo()
        #expect(editor.document.html() == "<p>loaded</p>")
        #expect(!editor.document.canUndo && editor.document.canRedo)
        editor.view.undoManager?.redo()
        #expect(editor.document.canUndo && !editor.document.canRedo)

        editor.document.setHTML("<p>other</p>")
        #expect(!editor.document.canUndo && !editor.document.canRedo)
    }

    @Test("undo elsewhere in the window is not the editor's")
    func undoIsNotShared() {
        let editor = Editor()
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = editor.view
        window.undoManager?.registerUndo(withTarget: window) { _ in }
        editor.document.contentDidChange()
        #expect(!editor.document.canUndo)
        // Replacing the content must not take the Subject field's history with it.
        editor.document.setHTML("<p>loaded</p>")
        #expect(window.undoManager?.canUndo == true)
    }

    // MARK: - Image descriptions

    @Test(
        "a description survives both dialects, and missing stays apart from empty",
        arguments: [
            ("", nil),
            (" alt=\"\"", ""),
            (" alt=\"A &quot;red&quot; &amp; blue &lt;logo&gt;\"", "A \"red\" & blue <logo>"),
        ] as [(String, String?)])
    func descriptionRoundTrip(attribute: String, alt: String?) {
        let canonical = Editor(html: "<p><img src=\"\(Self.png)\"\(attribute) width=\"1\"></p>")
        #expect(canonical.document.html() == "<p><img src=\"\(Self.png)\"\(attribute) width=\"1\"></p>")
        let web = Editor(html: "<p><img\(attribute) src=\"\(Self.png)\" width=\"1\"></p>", dialect: .web)
        #expect(
            web.document.html() == "<p style=\"margin:0;\"><img\(attribute) src=\"\(Self.png)\" width=\"1\"></p>")
        for editor in [canonical, web] {
            editor.selectImage()
            #expect(editor.document.selection.imageAlt == alt)
        }
    }

    @Test("an alt without a value is decorative, not missing", arguments: [EditorDialect.canonical, .web])
    func bareAlt(dialect: EditorDialect) {
        let editor = Editor(html: "<p><img src=\"\(Self.png)\" alt></p>", dialect: dialect)
        #expect(editor.document.html().contains(" alt=\"\""))
    }

    @Test("an aligned image keeps its description", arguments: [EditorDialect.canonical, .web])
    func alignedImageKeepsDescription(dialect: EditorDialect) {
        let editor = Editor(html: "<p>a<img src=\"\(Self.png)\" alt=\"Logo\"></p>", dialect: dialect)
        editor.selectImage(at: 1)
        editor.document.setImageAlignment(.center)
        #expect(editor.document.html().contains(" alt=\"Logo\""))
        #expect(editor.document.selection.imageAlt == "Logo")
    }

    @Test("describing an image is one undoable edit")
    func describeAndUndo() {
        let editor = Editor(html: "<p><img src=\"\(Self.png)\"></p>")
        editor.selectImage()
        let revision = editor.document.revision
        editor.document.setImageAlt("A & \"B\"")
        #expect(editor.document.html() == "<p><img src=\"\(Self.png)\" alt=\"A &amp; &quot;B&quot;\"></p>")
        #expect(editor.document.revision == revision + 1)
        editor.document.setImageAlt("A & \"B\"")
        #expect(editor.document.revision == revision + 1)

        editor.document.undo()
        #expect(editor.document.html() == "<p><img src=\"\(Self.png)\"></p>")
        #expect(editor.document.selection.imageAlt == nil)
        editor.document.redo()
        #expect(editor.document.selection.imageAlt == "A & \"B\"")
    }

    @Test("a remote image's box keeps its size when it is described")
    func describeRemoteImage() throws {
        let editor = Editor(
            html: "<p><img src=\"https://example.com/logo.png\" width=\"80\" height=\"20\"></p>", dialect: .web)
        editor.selectImage()
        editor.document.setImageAlt("Logo")
        let attachment = try #require(
            editor.document.storage.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
        #expect(attachment.displaySize == CGSize(width: 80, height: 20))
        #expect(editor.document.html().contains("alt=\"Logo\""))
    }

    @Test(
        "the two controls mean one alt",
        arguments: [
            ("  Logo\n", false, "Logo"), ("   ", false, nil), ("Logo", true, ""), ("", true, ""),
        ] as [(String, Bool, String?)])
    func descriptionForm(text: String, isDecorative: Bool, alt: String?) {
        var description = ImageDescription(alt: nil)
        #expect(!description.isDecorative)
        description.text = text
        description.isDecorative = isDecorative
        #expect(description.alt == alt)
        #expect(ImageDescription(alt: alt).alt == alt)
    }

    // MARK: - Toolbar state

    @Test("the closed menus name the setting at the caret")
    func toolbarTitles() {
        let editor = Editor(
            html: "<h2 style=\"text-align:center\">a</h2>"
                + "<p><span style=\"color:#ff0000;font-family:Georgia;font-size:20px\">b</span></p>")
        editor.view.setSelectedRange(NSRange(location: 0, length: 1))
        #expect(editor.document.selection.paragraphStyleTitle == "Heading 2")
        #expect(editor.document.selection.alignmentTitle == "Align centre")
        #expect(editor.document.selection.fontFamilyTitle == "Default")
        #expect(editor.document.selection.fontSizeTitle == "Default")
        #expect(EditorSelectionState.title(of: editor.document.selection.textColor) == "Default")

        editor.view.setSelectedRange(NSRange(location: 2, length: 1))
        #expect(editor.document.selection.paragraphStyleTitle == "Paragraph")
        #expect(editor.document.selection.alignmentTitle == "Default")
        #expect(editor.document.selection.fontFamilyTitle == "Georgia")
        #expect(editor.document.selection.fontSizeTitle == "20")
        #expect(EditorSelectionState.title(of: editor.document.selection.textColor) != "Default")
        #expect(EditorSelectionState.title(of: .textColor) == "Default")
    }

    @Test("an image without a description is told apart from a decorative one")
    func imageTitles() {
        var selection = EditorSelectionState()
        #expect(selection.imageDescriptionTitle.isEmpty)
        selection.isImageSelected = true
        #expect(selection.imageDescriptionTitle == "No description")
        selection.imageAlt = ""
        #expect(selection.imageDescriptionTitle == "Decorative image")
        selection.imageAlt = "Logo"
        #expect(selection.imageDescriptionTitle == "Logo")
    }
}
