// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailFixtures
import Testing

@testable import NextcloudMail

/// The web dialect against the web client itself: `web-editor-html.json` holds what the Mail
/// app's CKEditor made of each input, recorded from a live server on 2026-12-24.
@Suite("Web markup")
@MainActor
struct WebMarkupTests {
    private struct Recorded: Decodable {
        var input: String
        var web: String
    }

    private static let baseFont = NSFont.systemFont(ofSize: 13)

    private static func imported(_ html: String) -> NSAttributedString {
        WebMarkupImporter.attributedString(fromHTML: html, baseFont: baseFont)
    }

    private static func roundTrip(_ html: String) -> String {
        WebMarkupSerializer.html(from: imported(html), baseFont: baseFont)
    }

    private static func recorded() throws -> [String: Recorded] {
        try JSONDecoder().decode([String: Recorded].self, from: FixtureBytes.data("web-editor-html.json"))
    }

    // MARK: - Agreement with the web editor

    /// Inputs where the two differ on purpose: here styling written on a paragraph, a cell or
    /// `<strong>` is kept, and the web editor drops it; style sheets are the other way round.
    private static let intended: Set<String> = [
        "pStyle", "strongStyle", "tableStyled", "div", "style", "blockImg",
    ]

    @Test("every recorded input means the same in both editors")
    func agreesWithTheWebEditor() throws {
        for (name, sample) in try Self.recorded() where !Self.intended.contains(name) {
            #expect(Self.roundTrip(sample.input) == Self.roundTrip(sample.web), "\(name)")
        }
    }

    @Test("what either editor saved comes back unchanged")
    func fixedPoint() throws {
        for (name, sample) in try Self.recorded() {
            for html in [sample.input, sample.web] {
                let once = Self.roundTrip(html)
                #expect(Self.roundTrip(once) == once, "\(name)")
            }
        }
    }

    @Test("nothing the web editor keeps is reported as lost, but for a style sheet")
    func losses() throws {
        for (name, sample) in try Self.recorded() {
            let isStyleSheet = name == "style"
            #expect(WebMarkupImporter.losesContent(sample.web) == isStyleSheet, "\(name)")
        }
        #expect(WebMarkupImporter.losesContent("<blockquote><blockquote><p>x</p></blockquote></blockquote>"))
        #expect(WebMarkupImporter.losesContent("<p><video src=\"x\"></video></p>"))
    }

    // MARK: - Exact output

    @Test(
        "canonical spelling",
        arguments: [
            (
                "<p>a</p><p></p><p>b</p>",
                "<p style=\"margin:0;\">a</p><p style=\"margin:0;\">&nbsp;</p><p style=\"margin:0;\">b</p>"
            ),
            (
                "<table width=\"400\" onclick=\"x()\"><tr><td style=\"padding:4px;background:url(x)\">Jane</td><td></td></tr></table>",
                "<table width=\"400\"><tbody><tr><td style=\"padding:4px\"><p style=\"margin:0;\">Jane</p></td>"
                    + "<td><p style=\"margin:0;\">&nbsp;</p></td></tr></tbody></table>"
            ),
            (
                "<p><span style=\"font-size:10pt;font-family:Ubuntu, sans-serif;color:rgba(1,2,3,.5)\">x</span></p>",
                "<p style=\"margin:0;\"><span style=\"color:rgba(1,2,3,.5);font-family:Ubuntu, sans-serif;font-size:10pt\">x</span></p>"
            ),
            ("<p>a  b</p>", "<p style=\"margin:0;\">a b</p>"),
            ("<h5>x</h5><hr>", "<h5>x</h5><hr>"),
            (
                "<ul><li>a<ol><li>b</li><li>c</li></ol></li><li>d</li></ul>",
                "<ul><li>a<ol><li>b</li><li>c</li></ol></li><li>d</li></ul>"
            ),
            ("<ul><li><p>a</p><p>b</p></li></ul>", "<ul><li>a<br>b</li></ul>"),
        ])
    func spelling(input: String, output: String) {
        #expect(Self.roundTrip(input) == output)
    }

    @Test("typed spaces survive a mail client", arguments: [("a  b", "a &nbsp;b"), (" a ", "&nbsp;a&nbsp;")])
    func spaces(typed: String, html: String) {
        let document = EditorDocument(dialect: .web)
        document.setPlainText(typed)
        #expect(document.html() == "<p style=\"margin:0;\">\(html)</p>")
    }

    @Test("source indentation does not end up in a table's cells")
    func indentation() {
        let html =
            "<table>\n  <tbody>\n    <tr>\n      <td>\n        Jane\n      </td>\n    </tr>\n  </tbody>\n</table>\n"
        #expect(Self.imported(html).string == "Jane\n")
    }

    @Test(
        "links that run something unwrap; every other scheme stays",
        arguments: [
            ("javascript:alert(1)", false), (" java\tscript:x", false), ("data:text/html,x", false), ("sip:x", true),
            ("www.a.example", true), ("tel:+49", true),
        ])
    func links(href: String, isKept: Bool) {
        #expect(Self.roundTrip("<p><a href=\"\(href)\">x</a></p>").contains("<a ") == isKept)
    }

    @Test("a remote image is kept but never decoded or fetched")
    func remoteImage() throws {
        let html = "<p><img alt=\"Logo\" height=\"20\" src=\"https://example.com/logo.png\" width=\"80\"></p>"
        let text = Self.imported(html)
        let image = try #require(text.attribute(.editorImage, at: 0, effectiveRange: nil) as? EditorImage)
        #expect(image.src == "https://example.com/logo.png")
        let attachment = try #require(text.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
        #expect(attachment.image?.size == CGSize(width: 80, height: 20))
        #expect(Self.roundTrip(html).contains("src=\"https://example.com/logo.png\" width=\"80\""))
        // The composer's dialect still refuses it.
        #expect(!HTMLImporter.attributedString(fromHTML: html, baseFont: Self.baseFont).string.contains("\u{FFFC}"))
    }

    // MARK: - Editing

    private static func makeEditor(_ html: String) -> (EditorDocument, ComposerTextView) {
        let document = EditorDocument(dialect: .web)
        let view = ComposerTextView.make(document: document)
        document.setHTML(html)
        return (document, view)
    }

    private static let table = "<table><tr><td>Jane</td><td>Acme</td></tr></table>"

    private static func cells(_ first: String, _ second: String) -> String {
        "<table><tbody><tr><td>\(first)</td><td>\(second)</td></tr></tbody></table>"
    }

    private static func line(_ text: String) -> String { "<p style=\"margin:0;\">\(text)</p>" }

    @Test("typing and Enter stay in the cell")
    func typingInACell() {
        let (document, view) = Self.makeEditor(Self.table)
        view.insertText("t", replacementRange: NSRange(location: 4, length: 0))
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertNewline(nil)
        view.insertText("CEO", replacementRange: view.selectedRange())
        #expect(document.html() == Self.cells(Self.line("Janet") + Self.line("CEO"), Self.line("Acme")))
    }

    @Test("a paste joins the cell, and keeps its own formatting")
    func pastingIntoACell() {
        let (document, view) = Self.makeEditor(Self.table)
        view.setSelectedRange(NSRange(location: 0, length: 4))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("signature-test"))
        pasteboard.clearContents()
        pasteboard.setString("<p><b>Bob</b></p><p>CTO</p>", forType: .html)
        #expect(view.readSelection(from: pasteboard, type: .html))
        #expect(
            document.html()
                == Self.cells(Self.line("<strong>Bob</strong>") + Self.line("CTO"), Self.line("Acme")))
    }

    @Test("a pasted table starts on its own line; a copied one comes back whole")
    func pastingATable() {
        let (document, view) = Self.makeEditor("<p>ab</p>")
        view.setSelectedRange(NSRange(location: 1, length: 0))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("signature-test"))
        pasteboard.clearContents()
        pasteboard.setString(Self.table, forType: .html)
        #expect(view.readSelection(from: pasteboard, type: .html))
        let html = Self.line("a") + Self.cells(Self.line("Jane"), Self.line("Acme")) + Self.line("b")
        #expect(document.html() == html)

        view.selectAll(nil)
        pasteboard.clearContents()
        #expect(view.writeSelection(to: pasteboard, type: .html))
        #expect(pasteboard.string(forType: .html) == html)
    }

    @Test("formatting inside a cell keeps the table")
    func formattingInACell() {
        let (document, view) = Self.makeEditor(Self.table)
        view.setSelectedRange(NSRange(location: 0, length: 4))
        document.refreshSelectionState()
        document.setHeading(2)
        document.setAlignment(.center)
        #expect(document.html() == Self.cells("<h2 style=\"text-align:center;\">Jane</h2>", Self.line("Acme")))
        document.toggleList(.unordered)
        #expect(document.html().contains("<td><ul><li style=\"text-align:center;\">Jane</li></ul></td>"))
    }

    @Test("a colour or size from the toolbar replaces the written one")
    func toolbarReplacesWrittenStyle() {
        let (document, view) = Self.makeEditor(
            "<p><span style=\"color:hsl(0, 75%, 60%);font-size:10pt\">x</span></p>")
        view.setSelectedRange(NSRange(location: 0, length: 1))
        document.setTextColor(NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        #expect(document.html() == Self.line("<span style=\"color:#0000ff;font-size:10pt\">x</span>"))
        document.setFontSize(20)
        #expect(document.html() == Self.line("<span style=\"color:#0000ff;font-size:20px\">x</span>"))
        document.removeFormatting()
        #expect(document.html() == Self.line("x"))
    }

    @Test("a new link drops the old one's attributes")
    func replacingALink() throws {
        let (document, view) = Self.makeEditor("<p><a href=\"https://a.example\" title=\"A\">x</a></p>")
        view.setSelectedRange(NSRange(location: 0, length: 1))
        document.applyLink(try #require(URL(string: "https://b.example")))
        #expect(document.html() == Self.line("<a href=\"https://b.example\">x</a>"))
    }

    @Test("Tab nests a list item, Shift-Tab brings it back")
    func nestingLists() {
        let (document, view) = Self.makeEditor("<ul><li>a</li><li>b</li></ul>")
        view.setSelectedRange(NSRange(location: 2, length: 1))
        document.refreshSelectionState()
        view.insertTab(nil)
        #expect(document.html() == "<ul><li>a<ul><li>b</li></ul></li></ul>")
        view.insertBacktab(nil)
        #expect(document.html() == "<ul><li>a</li><li>b</li></ul>")
    }

    @Test("numbering skips deeper items and restarts in another cell")
    func ordinals() {
        let text = Self.imported(
            "<ol><li>a<ul><li>x</li></ul></li><li>b</li></ol><table><tr><td><ol><li>c</li></ol></td></tr></table>")
        func ordinal(of item: String) -> Int {
            let location = (text.string as NSString).range(of: item).location
            let block = text.attribute(.editorBlock, at: location, effectiveRange: nil) as? EditorBlock
            return ListMarkerLayoutManager.ordinal(at: location, block: block ?? .paragraph, in: text)
        }
        #expect(ordinal(of: "a") == 1)
        #expect(ordinal(of: "b") == 2)
        #expect(ordinal(of: "c") == 1)
    }
}
