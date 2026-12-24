// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit

/// HTML → attributed string, over the fixed tag set and nothing else.
///
/// Built on `HTMLScanner.tokens(of:)` and `HTMLEntities.decode`, never on
/// `NSAttributedString(html:)` — that initialiser runs WebKit and can fetch remote
/// resources, and pasting into a composer must never make a network request
/// ([ADR-0065](../../docs/decisions/0065-native-rich-text-editor.md)). The same property
/// holds inside the model: only `data:` image sources import at all, so the resulting
/// string cannot hold a fetchable reference.
///
/// Anything outside the tag set imports as its text content; one pass through this importer
/// makes any input canonical for ``HTMLSerializer``
/// ([ADR-0073](../../docs/decisions/0073-editor-canonical-html.md)).
enum HTMLImporter {

    static func attributedString(fromHTML html: String, baseFont: NSFont) -> NSAttributedString {
        var builder = Builder(metrics: EditorFontMetrics(baseFont: baseFont))
        for token in HTMLScanner.tokens(of: html) {
            switch token {
            case .text(let text):
                builder.appendText(HTMLEntities.decode(text))
            case .startTag(let tag):
                builder.open(tag)
            case .endTag(let name):
                builder.close(name)
            case .comment:
                break
            }
        }
        return builder.finish()
    }

    private static let hiddenTags: Set<String> = ["style", "script", "title"]

    // MARK: - What an import drops

    /// Whether importing `html` drops something a reader would see: a table's layout, a
    /// remote image, styling outside the tag set. The Signature page asks before it saves over
    /// markup the web client made.
    static func losesContent(_ html: String) -> Bool {
        HTMLScanner.tokens(of: html).contains { token in
            guard case .startTag(let tag) = token else { return false }
            if tag.name == "img" { return tag["src"]?.hasPrefix("data:") != true || dropsStyle(of: tag) }
            guard keptTags.contains(tag.name) else { return true }
            if tag.name == "a", let href = tag["href"], Builder.safeLink(href) == nil { return true }
            return dropsStyle(of: tag)
        }
    }

    /// Kept, or without any effect of their own on how the message looks.
    private static let keptTags: Set<String> = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "ul", "ol", "blockquote", "br", "strong", "b", "em",
        "i", "u", "s", "strike", "del", "sub", "sup", "a", "span", "html", "head", "body", "meta", "title",
    ]

    private static func dropsStyle(of tag: HTMLStartTag) -> Bool {
        guard let style = tag["style"] else { return false }
        return Builder.declarations(in: style).contains { name, value in
            // The web editor writes `margin:0` on every paragraph.
            if name.hasPrefix("margin") || name.hasPrefix("padding") { return false }
            switch (tag.name, name) {
            case ("span", "color"), ("span", "background-color"): return EditorColor.color(fromCSS: value) == nil
            case ("span", "font-family"): return false
            case ("span", "font-size"): return Builder.fontSize(fromCSS: value) == nil
            case ("span", _), ("a", _), ("img", _): return true
            case (_, "text-align"): return false
            default: return true
            }
        }
    }

    /// The inline formatting in force while tags are open. A stack of these, one snapshot
    /// pushed per recognised start tag, restores exactly on the matching end tag.
    private struct InlineStyle {
        var bold = false
        var italic = false
        var underline = false
        var strikethrough = false
        /// +1 sup, −1 sub, 0 neither.
        var script = 0
        var link: URL?
        var color: NSColor?
        var background: NSColor?
        var fontFamily: String?
        var fontSize: CGFloat?
    }

    private struct ImportedBlock {
        var block: EditorBlock
        var alignment: NSTextAlignment?
        var direction: NSWritingDirection?
        var content = NSMutableAttributedString()
    }

    private struct Builder {
        let metrics: EditorFontMetrics
        var blocks: [ImportedBlock] = []
        var current: ImportedBlock?
        var inlineStack: [(tag: String, saved: InlineStyle)] = []
        var inline = InlineStyle()
        var quoteDepth = 0
        var listStack: [EditorListKind] = []
        /// The alignment class of the open `<figure>`, for the images inside it.
        var figureAlignment: EditorImageAlignment?
        /// Inside `<style>` and the like, whose text is not content.
        var hiddenDepth = 0

        // MARK: - Tags

        mutating func open(_ tag: HTMLStartTag) {
            if HTMLImporter.hiddenTags.contains(tag.name) {
                if !tag.isSelfClosing { hiddenDepth += 1 }
                return
            }
            switch tag.name {
            case "p", "div":
                beginBlock(kind: .paragraph, tag: tag)
            case "figure":
                beginFigure(tag)
            case "h1", "h2", "h3":
                // The name is three characters, the third a digit; the scanner lowercased it.
                let level = Int(String(tag.name.dropFirst())) ?? 1
                beginBlock(kind: .heading(level), tag: tag)
            case "h4", "h5", "h6":
                // CKEditor's "Heading 3" is an h4; the set stops at h3.
                beginBlock(kind: .heading(3), tag: tag)
            case "table", "tr":
                closeBlock()
            case "td", "th":
                separateCell()
            case "li":
                beginBlock(kind: .listItem(listStack.last ?? .unordered), tag: tag)
            case "ul":
                closeBlock()
                listStack.append(.unordered)
            case "ol":
                closeBlock()
                listStack.append(.ordered)
            case "blockquote":
                closeBlock()
                quoteDepth += 1
            case "br":
                appendRaw("\u{2028}")
            case "img":
                appendImage(tag)
            case "strong", "b":
                push(tag.name, tag.isSelfClosing) { $0.bold = true }
            case "em", "i":
                push(tag.name, tag.isSelfClosing) { $0.italic = true }
            case "u":
                push(tag.name, tag.isSelfClosing) { $0.underline = true }
            case "s", "strike", "del":
                push(tag.name, tag.isSelfClosing) { $0.strikethrough = true }
            case "sub":
                push(tag.name, tag.isSelfClosing) { $0.script = -1 }
            case "sup":
                push(tag.name, tag.isSelfClosing) { $0.script = 1 }
            case "a":
                push(tag.name, tag.isSelfClosing) { $0.link = Self.safeLink(tag["href"]) }
            case "span":
                push(tag.name, tag.isSelfClosing) { Self.applySpanStyle(tag["style"], to: &$0) }
            default:
                // Outside the tag set: the markup is dropped, the content stays.
                break
            }
        }

        mutating func close(_ name: String) {
            if HTMLImporter.hiddenTags.contains(name) {
                hiddenDepth = max(0, hiddenDepth - 1)
                return
            }
            switch name {
            case "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "table", "tr":
                closeBlock()
            case "figure":
                closeBlock()
                figureAlignment = nil
            case "ul", "ol":
                closeBlock()
                if !listStack.isEmpty { listStack.removeLast() }
            case "blockquote":
                closeBlock()
                quoteDepth = max(0, quoteDepth - 1)
            default:
                // Pop to the matching start tag. Unmatched end tags are ignored, which is
                // also what makes self-closed inline tags harmless: nothing was pushed.
                guard let index = inlineStack.lastIndex(where: { $0.tag == name }) else { return }
                inline = inlineStack[index].saved
                inlineStack.removeSubrange(index...)
            }
        }

        mutating func push(_ tag: String, _ isSelfClosing: Bool, _ change: (inout InlineStyle) -> Void) {
            guard !isSelfClosing else { return }
            inlineStack.append((tag, inline))
            change(&inline)
        }

        // MARK: - Blocks

        mutating func beginBlock(kind: EditorBlock.Kind, tag: HTMLStartTag) {
            closeBlock()
            var block = ImportedBlock(block: EditorBlock(kind: kind, isQuoted: quoteDepth > 0))
            if let dir = tag["dir"] {
                switch dir.lowercased() {
                case "rtl": block.direction = .rightToLeft
                case "ltr": block.direction = .leftToRight
                default: break
                }
            }
            if let style = tag["style"] {
                switch Self.declarations(in: style)["text-align"] {
                case "left": block.alignment = .left
                case "center": block.alignment = .center
                case "right": block.alignment = .right
                case "justify": block.alignment = .justified
                default: break
                }
            }
            current = block
        }

        /// A figure is a paragraph of its own. The alignment comes from CKEditor's class
        /// alone, as it does on the web; the inline styles beside it are the outgoing copy
        /// for other clients, and a figure without a class stays unaligned.
        mutating func beginFigure(_ tag: HTMLStartTag) {
            closeBlock()
            let classes = (tag["class"] ?? "").split(whereSeparator: \.isWhitespace)
            figureAlignment = EditorImageAlignment.allCases.first { classes.contains(Substring($0.rawValue)) }
            var block = ImportedBlock(block: EditorBlock(kind: .paragraph, isQuoted: quoteDepth > 0))
            block.alignment = figureAlignment?.textAlignment
            current = block
        }

        mutating func closeBlock() {
            guard let block = current else { return }
            blocks.append(block)
            current = nil
        }

        /// Text with no open block starts an implicit paragraph — `text<br>more` without a
        /// `<p>` is still mail HTML.
        mutating func ensureBlock() {
            if current == nil {
                var kind = EditorBlock.Kind.paragraph
                if let listKind = listStack.last { kind = .listItem(listKind) }
                current = ImportedBlock(block: EditorBlock(kind: kind, isQuoted: quoteDepth > 0))
            }
        }

        // MARK: - Content

        /// A table row becomes one line, so its cells need something between them.
        mutating func separateCell() {
            guard let last = current?.content.string.last, !last.isWhitespace else { return }
            appendRaw(" ")
        }

        mutating func appendText(_ decoded: String) {
            guard hiddenDepth == 0 else { return }
            // HTML newlines are formatting, not content: a run of them collapses to one
            // space inside a block and to nothing between blocks.
            let normalized = Self.collapseLineWhitespace(decoded)
            if current == nil, normalized.trimmingCharacters(in: .whitespaces).isEmpty { return }
            appendRaw(normalized)
        }

        mutating func appendRaw(_ text: String) {
            guard !text.isEmpty else { return }
            ensureBlock()
            current?.content.append(NSAttributedString(string: text, attributes: attributes()))
        }

        mutating func appendImage(_ tag: HTMLStartTag) {
            guard let src = tag["src"], src.hasPrefix("data:") else { return }
            ensureBlock()
            let width = tag["width"].flatMap(Int.init)
            let attachment = NSTextAttachment()
            if let image = Self.decodeDataURL(src) {
                attachment.image = image
                if let width, image.size.width > 0 {
                    let height = CGFloat(width) * image.size.height / image.size.width
                    attachment.bounds = CGRect(x: 0, y: 0, width: CGFloat(width), height: height)
                }
            }
            let string = NSMutableAttributedString(attachment: attachment)
            var attrs = attributes()
            attrs[.editorImage] = EditorImage(src: src, width: width, alignment: figureAlignment)
            string.addAttributes(attrs, range: NSRange(location: 0, length: string.length))
            current?.content.append(string)
        }

        func attributes() -> [NSAttributedString.Key: Any] {
            let block = current?.block ?? .paragraph
            var font = metrics.font(for: block)
            if let family = inline.fontFamily {
                font = NSFontManager.shared.convert(font, toFamily: family)
            }
            if let size = inline.fontSize {
                font = NSFontManager.shared.convert(font, toSize: size)
            }
            if inline.bold { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
            if inline.italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }

            var attrs: [NSAttributedString.Key: Any] = [.font: font, .editorBlock: block]
            if inline.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if inline.strikethrough { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if inline.script != 0 { attrs[.superscript] = inline.script }
            if let link = inline.link { attrs[.link] = link }
            if let color = inline.color { attrs[.foregroundColor] = color }
            if let background = inline.background { attrs[.backgroundColor] = background }
            return attrs
        }

        // MARK: - Assembly

        mutating func finish() -> NSAttributedString {
            closeBlock()
            let result = NSMutableAttributedString()
            for (index, block) in blocks.enumerated() {
                let start = result.length
                result.append(block.content)
                if index < blocks.count - 1 {
                    // The separator carries the block's attributes so an empty paragraph
                    // still knows what it is.
                    result.append(NSAttributedString(string: "\n", attributes: separatorAttributes(for: block)))
                }
                let range = NSRange(location: start, length: result.length - start)
                let style = NSMutableParagraphStyle()
                let presentation = EditorPresentation.paragraphStyle(for: block.block, merging: nil)
                style.setParagraphStyle(presentation)
                if let alignment = block.alignment { style.alignment = alignment }
                if let direction = block.direction { style.baseWritingDirection = direction }
                if range.length > 0 { result.addAttribute(.paragraphStyle, value: style, range: range) }
            }
            return result
        }

        func separatorAttributes(for block: ImportedBlock) -> [NSAttributedString.Key: Any] {
            [.font: metrics.font(for: block.block), .editorBlock: block.block]
        }

        // MARK: - Parsing helpers

        static func collapseLineWhitespace(_ text: String) -> String {
            guard text.contains(where: isLineWhitespace) else { return text }
            var out = ""
            out.reserveCapacity(text.count)
            var inRun = false
            for character in text {
                if isLineWhitespace(character) {
                    if !inRun { out.append(" ") }
                    inRun = true
                } else {
                    inRun = false
                    out.append(character)
                }
            }
            return out
        }

        /// `\r\n` is one `Character`, equal to neither half.
        static func isLineWhitespace(_ character: Character) -> Bool {
            character == "\n" || character == "\r" || character == "\r\n" || character == "\t"
        }

        /// `color:#f00; font-size: 13px` → ["color": "#f00", "font-size": "13px"].
        static func declarations(in style: String) -> [String: String] {
            var result: [String: String] = [:]
            for declaration in style.split(separator: ";") {
                guard let colon = declaration.firstIndex(of: ":") else { continue }
                let name = declaration[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = declaration[declaration.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if !name.isEmpty, !value.isEmpty { result[name] = value }
            }
            return result
        }

        static func applySpanStyle(_ style: String?, to inline: inout InlineStyle) {
            guard let style else { return }
            let declarations = declarations(in: style)
            if let value = declarations["color"], let color = EditorColor.color(fromCSS: value) {
                inline.color = color
            }
            if let value = declarations["background-color"], let color = EditorColor.color(fromCSS: value) {
                inline.background = color
            }
            if let value = declarations["font-family"], let first = value.split(separator: ",").first {
                // The first family of the list, unquoted: the canonical form writes one.
                let family =
                    first
                    .trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                if !family.isEmpty { inline.fontFamily = family }
            }
            if let value = declarations["font-size"], let size = fontSize(fromCSS: value) {
                inline.fontSize = size
            }
        }

        /// Absolute sizes only, in whole px; the relative ones depend on the reader's client.
        static func fontSize(fromCSS value: String) -> CGFloat? {
            let text = value.lowercased()
            let scale: Double
            if text.hasSuffix("px") {
                scale = 1
            } else if text.hasSuffix("pt") {
                scale = 4.0 / 3.0
            } else {
                return nil
            }
            guard let number = Double(text.dropLast(2).trimmingCharacters(in: .whitespaces)),
                (1...200).contains(number)
            else { return nil }
            return CGFloat((number * scale).rounded())
        }

        /// Only schemes a mail body may carry. Anything else unwraps to plain text, which is
        /// the same fail-safe the message renderer applies.
        static func safeLink(_ href: String?) -> URL? {
            guard let href, let url = URL(string: href), let scheme = url.scheme?.lowercased(),
                ["http", "https", "mailto", "tel"].contains(scheme)
            else { return nil }
            return url
        }

        static func decodeDataURL(_ src: String) -> NSImage? {
            guard let comma = src.firstIndex(of: ",") else { return nil }
            let header = src[src.startIndex..<comma]
            guard header.lowercased().hasSuffix(";base64") else { return nil }
            guard let data = Data(base64Encoded: String(src[src.index(after: comma)...])) else { return nil }
            return NSImage(data: data)
        }
    }
}

extension HTMLStartTag {
    /// The first value of a named attribute, the shape every lookup here wants.
    subscript(name: String) -> String? {
        attributes.first(where: { $0.name == name })?.value
    }
}
