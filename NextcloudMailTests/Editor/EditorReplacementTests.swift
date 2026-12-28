// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Testing

@testable import NextcloudMail

/// Replacing a part of the document with text from outside it (ADR-0255).
@Suite("Editor replacement")
@MainActor
struct EditorReplacementTests {
    private static func makeEditor(_ html: String) -> (EditorDocument, ComposerTextView) {
        let document = EditorDocument()
        let view = ComposerTextView.make(document: document)
        document.setHTML(html)
        return (document, view)
    }

    private static func range(of text: String, in document: EditorDocument) -> NSRange {
        (document.storage.string as NSString).range(of: text)
    }

    @Test func onlyTheRangeChangesAndUndoBringsItBack() {
        let html = "<p><strong>Hello</strong> Jane,</p><p>i has finish</p><ul><li>one</li></ul>"
        let (document, view) = Self.makeEditor(html)
        let before = document.html()
        #expect(
            document.replaceText(in: Self.range(of: "i has finish", in: document), with: "I finished", actionName: "X"))
        #expect(document.html() == before.replacingOccurrences(of: "i has finish", with: "I finished"))
        #expect((document.storage.string as NSString).substring(with: view.selectedRange()) == "I finished")
        view.undoManager?.undo()
        #expect(document.html() == before)
    }

    @Test func partOfAFormattedLineKeepsTheRest() {
        let (document, _) = Self.makeEditor(
            #"<p>see <a href="https://x.example">the page</a> <strong>now</strong></p>"#)
        document.replaceText(in: Self.range(of: "the page", in: document), with: "it", actionName: "X")
        #expect(document.html() == "<p>see it <strong>now</strong></p>")
    }

    @Test func markupLinksAndTriggersAreOnlyCharacters() {
        for text in ["<b>x</b> & https://x.example", "@", "/", "!", ":"] {
            let (document, _) = Self.makeEditor("<p>old</p>")
            document.replaceText(in: NSRange(location: 0, length: 3), with: text, actionName: "X")
            #expect(document.plainText() == text)
            #expect(document.trigger == nil)
            #expect(!document.html().contains("<b>") && !document.html().contains("<a"))
        }
    }

    @Test func controlCharactersAndImagePlaceholdersAreDropped() {
        let (document, _) = Self.makeEditor("<p>old</p>")
        document.replaceText(
            in: NSRange(location: 0, length: 3), with: "a\u{FFFC}\u{0}b\r\nc\u{2028}d", actionName: "X")
        #expect(document.html() == "<p>ab</p><p>c</p><p>d</p>")
    }

    @Test func linesKeepTheParagraphKindsTheyReplace() {
        let html = "<h2>title</h2><p>text</p><ul><li>one</li><li>two</li></ul><p>end</p>"
        let (same, _) = Self.makeEditor(html)
        let range = NSRange(location: 0, length: (same.storage.string as NSString).range(of: "\nend").location)
        same.replaceText(in: range, with: "Title\nText\nOne\nTwo", actionName: "X")
        #expect(same.html() == "<h2>Title</h2><p>Text</p><ul><li>One</li><li>Two</li></ul><p>end</p>")

        let (list, _) = Self.makeEditor("<ul><li>one</li><li>two</li></ul>")
        list.replaceText(in: NSRange(location: 0, length: list.storage.length), with: "a\nb\nc", actionName: "X")
        #expect(list.html() == "<ul><li>a</li><li>b</li><li>c</li></ul>")

        let (mixed, _) = Self.makeEditor("<h2>title</h2><p>text</p>")
        mixed.replaceText(in: NSRange(location: 0, length: mixed.storage.length), with: "a\nb\nc", actionName: "X")
        #expect(mixed.html() == "<h2>a</h2><p>b</p><p>c</p>")
    }

    @Test func insertingIntoAnEmptyMessage() {
        let (document, _) = Self.makeEditor("")
        #expect(document.replaceText(in: NSRange(location: 0, length: 0), with: "Hi\n\nBye", actionName: "X"))
        #expect(document.plainText() == "Hi\n\nBye")
    }

    @Test func theRangeToRewriteLeavesBlankEdgesAlone() {
        let (document, view) = Self.makeEditor("<p>one two </p><p></p>")
        #expect(document.textRangeToRewrite == NSRange(location: 0, length: 7))
        view.setSelectedRange(NSRange(location: 3, length: 5))
        #expect(document.textRangeToRewrite == NSRange(location: 4, length: 3))
        view.setSelectedRange(NSRange(location: 3, length: 1))
        #expect(document.textRangeToRewrite == nil)
    }

    @Test func textIsFoundWhereItMovedToAndNeverGuessed() {
        let (document, view) = Self.makeEditor("<p>alpha beta</p>")
        let range = Self.range(of: "beta", in: document)
        #expect(document.locate("beta", near: range) == range)
        view.insertText("new ", replacementRange: NSRange(location: 0, length: 0))
        #expect(document.locate("beta", near: range) == NSRange(location: range.location + 4, length: 4))
        view.insertText("beta ", replacementRange: NSRange(location: 0, length: 0))
        #expect(document.locate("beta", near: range) == nil)
        #expect(document.locate("gamma", near: range) == nil)
    }
}
