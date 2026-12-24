// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Testing

@testable import NextcloudMail

/// What the importer puts *into* the attributed string — the attribute-level contract the
/// fixed-point suite exercises end to end.
@Suite("HTML importer")
struct HTMLImporterTests {
    private static let baseFont = NSFont.systemFont(ofSize: 13)

    private static func imported(_ html: String) -> NSAttributedString {
        HTMLImporter.attributedString(fromHTML: html, baseFont: baseFont)
    }

    @Test("paragraphs join on single separators with no trailing newline")
    static func paragraphJoining() {
        #expect(imported("<p>a</p><p>b</p>").string == "a\nb")
        #expect(imported("<p>a<br>b</p>").string == "a\u{2028}b")
        #expect(imported("").length == 0)
    }

    @Test("entities decode, including the numeric ones")
    static func entities() {
        #expect(imported("<p>a &amp; b</p>").string == "a & b")
        #expect(imported("<p>&#8364;5</p>").string == "€5")
        #expect(imported("<p>&nbsp;</p>").string == "\u{00A0}")
    }

    @Test("block identity is the custom attribute, not a font guess")
    static func blockAttribute() throws {
        let heading = imported("<h2>x</h2>")
        let block = try #require(heading.attribute(.editorBlock, at: 0, effectiveRange: nil) as? EditorBlock)
        #expect(block.kind == .heading(2))
        #expect(!block.isQuoted)

        let quoted = imported("<blockquote><p>x</p></blockquote>")
        let quotedBlock = try #require(quoted.attribute(.editorBlock, at: 0, effectiveRange: nil) as? EditorBlock)
        #expect(quotedBlock.kind == .paragraph)
        #expect(quotedBlock.isQuoted)
    }

    @Test("a heading's font is the derived heading font, so it serialises bare")
    static func headingFont() throws {
        let string = imported("<h1>x</h1>")
        let font = try #require(string.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(font.pointSize == 26)
        #expect(font.fontDescriptor.symbolicTraits.contains(.bold))
    }

    @Test("list paragraphs carry their kind and a text list for the marker")
    static func listAttributes() throws {
        let string = imported("<ol><li>a</li></ol>")
        let block = try #require(string.attribute(.editorBlock, at: 0, effectiveRange: nil) as? EditorBlock)
        #expect(block.kind == .listItem(.ordered))
        let style = try #require(string.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.textLists.count == 1)
    }

    @Test("direction and alignment land in the paragraph style")
    static func directionAndAlignment() throws {
        let string = imported("<p dir=\"rtl\" style=\"text-align:right\">x</p>")
        let style = try #require(string.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.baseWritingDirection == .rightToLeft)
        #expect(style.alignment == .right)
    }

    @Test("a data image becomes an attachment that keeps the original bytes")
    static func dataImage() throws {
        let png =
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
        let src = "data:image/png;base64,\(png)"
        let string = imported("<p><img src=\"\(src)\" width=\"1\"></p>")
        #expect(string.string == "\u{FFFC}")
        let image = try #require(string.attribute(.editorImage, at: 0, effectiveRange: nil) as? EditorImage)
        #expect(image.src == src)
        #expect(image.width == 1)
        let attachment = try #require(string.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
        #expect(attachment.image != nil)
    }

    @Test("a figure's alignment class lands on the image and draws as its paragraph's alignment")
    static func figureAlignment() throws {
        let src =
            "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
        let string = imported(
            "<p>a</p><figure class=\"image image-style-block-align-right\"><img src=\"\(src)\"></figure>")
        #expect(string.string == "a\n\u{FFFC}")
        let image = try #require(string.attribute(.editorImage, at: 2, effectiveRange: nil) as? EditorImage)
        #expect(image.alignment == .right)
        let style = try #require(string.attribute(.paragraphStyle, at: 2, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.alignment == .right)
        #expect(string.figureAlignment(at: 2) == .right)

        let bare = imported("<figure class=\"image\"><img src=\"\(src)\"></figure>")
        #expect((bare.attribute(.editorImage, at: 0, effectiveRange: nil) as? EditorImage)?.alignment == nil)
    }

    @Test("whitespace-only text between blocks is dropped; inside a block it is content")
    static func whitespace() {
        #expect(imported("<p>a</p>   \n   <p>b</p>").string == "a\nb")
        #expect(imported("<p>a   b</p>").string == "a   b")
    }

    @Test("unknown markup keeps its text in reading order")
    static func unknownMarkup() {
        #expect(imported("<article><section>a</section><footer>b</footer></article>").string == "ab")
    }

    // MARK: - Web-made signatures

    @Test("table cells keep a gap and rows their own line")
    static func tables() {
        let table = "<table><tr><td>Jane</td><td>Acme</td></tr><tr><td>Tel</td><td>+49 1</td></tr></table>"
        #expect(imported(table).string == "Jane Acme\nTel +49 1")
        #expect(imported("<table><tr><td><p>Jane</p></td><td><p>Acme</p></td></tr></table>").string == "Jane\nAcme")
    }

    @Test("a style sheet is not text, and CRLF between blocks is not a line")
    static func invisibleText() {
        #expect(imported("<style>p{color:red}</style><p>Jane</p>").string == "Jane")
        #expect(imported("<p>Jane</p>\r\n<p>Acme</p>").string == "Jane\nAcme")
    }

    @Test(
        "colours the web client writes survive",
        arguments: [
            ("hsl(0, 100%, 50%)", "#ff0000"), ("hsl(120,100%,25%)", "#008000"), ("hsl(240, 75%, 60%)", "#4c4ce6"),
            ("rgba(1, 2, 3, 1)", "#010203"), ("rgb(255, 0, 0)", "#ff0000"), ("red", "#ff0000"),
        ])
    static func colours(css: String, hex: String) throws {
        #expect(EditorColor.css(from: try #require(EditorColor.color(fromCSS: css))) == hex)
    }

    @Test(
        "a colour that cannot be kept is refused", arguments: ["rgba(1, 2, 3, 0.5)", "hsl(0, 5, 5)", "nope", "rgb(1)"])
    static func refusedColours(css: String) {
        #expect(EditorColor.color(fromCSS: css) == nil)
    }

    @Test(
        "what the editor can show is not reported as lost",
        arguments: [
            "<p style=\"margin:0;\">Jane<br><strong>Acme</strong></p>",
            "<p><span style=\"color:hsl(0, 75%, 60%);font-size:12pt;font-family:Arial, sans-serif\">x</span></p>",
            "<p style=\"text-align:center\"><a href=\"tel:+491\">call</a></p><ul><li>a</li></ul>",
            "<p><img src=\"data:image/png;base64,AAAA\"></p>",
        ])
    static func lossless(html: String) {
        #expect(!HTMLImporter.losesContent(html))
    }

    @Test(
        "what the editor drops is reported",
        arguments: [
            "<table><tr><td>a</td></tr></table>", "<p><img src=\"https://example.com/logo.png\"></p>", "<hr>",
            "<p style=\"color:red\">x</p>", "<p><span style=\"color:rgba(0,0,0,.5)\">x</span></p>",
            "<p><font color=\"red\">x</font></p>", "<p><a href=\"sip:x\">x</a></p>",
        ])
    static func lossy(html: String) {
        #expect(HTMLImporter.losesContent(html))
    }
}
