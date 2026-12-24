// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// The three pieces a message body is made of. One order drives both what the composer draws
/// and what it sends, so the two cannot disagree.
nonisolated enum BodyBlock: Hashable, Sendable {
    case editor
    case signature
    case quote

    /// - Parameters:
    ///   - signatureAboveQuote: the account's "Place signature above quoted text".
    ///   - replyBelowQuote: the `reply-mode` preference is Bottom. The signature then follows
    ///     the reply, which is already under the quote, whatever the account says.
    static func order(
        hasSignature: Bool, hasQuote: Bool, signatureAboveQuote: Bool, replyBelowQuote: Bool
    ) -> [BodyBlock] {
        let all: [BodyBlock] =
            replyBelowQuote
            ? [.quote, .editor, .signature]
            : signatureAboveQuote ? [.editor, .signature, .quote] : [.editor, .quote, .signature]
        return all.filter { ($0 != .signature || hasSignature) && ($0 != .quote || hasQuote) }
    }
}

/// A stored HTML body taken apart again: what goes in the editor, and the signature and quote
/// that stay outside it (ADR-0089, ADR-0131).
///
/// The pieces are cut out of the string by offset, never re-serialised, so a quote or a
/// signature leaves here exactly as it was stored.
nonisolated struct ComposedHTML: Equatable, Sendable {
    var editor: String
    /// The content of the top-level `<div class="signature">`; nil when there is none, which
    /// is not the same as an empty one.
    var signature: String?
    var quote: String?
    var signatureAboveQuote = false
    var replyBelowQuote = false

    /// The wrappers both this app and the web client write.
    static func signatureBlock(_ html: String) -> String { "<div class=\"signature\">\(html)</div>" }
    static func quoteBlock(_ html: String) -> String { "<div class=\"quote\">\(html)</div>" }

    init(splitting html: String) {
        guard let block = Node.topLevel(of: html).first(where: { $0.isDiv(ofClass: "signature") }) else {
            self.init(quoteIn: html)
            return
        }
        let before = String(html[..<block.outer.lowerBound])
        let after = String(html[block.outer.upperBound...])
        self.init(quoteIn: before)
        if !SignatureText.isBlank(after) {
            let rest = ComposedHTML(quoteIn: after)
            replyBelowQuote = false
            if rest.quote == nil, SignatureText.isBlank(before) {
                // Nothing but text under the signature: that is the message.
                editor = after
            } else {
                // Whatever follows the signature stays there, as a quote does.
                editor = before
                quote = SignatureText.isBlank(rest.editor) ? rest.quote : after
                signatureAboveQuote = true
            }
        }
        signature = Self.droppingDelimiter(String(html[block.inner]))
    }

    /// Splits off a quote at either end of the body. A quote with text on both sides stays in
    /// the editor, where its place in the text is kept.
    private init(quoteIn html: String) {
        editor = html
        guard let found = Self.quote(in: html) else { return }
        let before = String(html[..<found.range.lowerBound])
        let after = String(html[found.range.upperBound...])
        if SignatureText.isBlank(after) {
            editor = before
        } else if SignatureText.isBlank(before) {
            editor = after
            replyBelowQuote = true
        } else {
            return
        }
        quote = String(html[found.content])
    }

    /// The marked quote, or one of the two shapes this app's first release wrote unmarked: a
    /// header paragraph and `<blockquote type="cite">`, and a forward's header and `<div>`.
    private static func quote(in html: String) -> (range: Range<String.Index>, content: Range<String.Index>)? {
        let nodes = Node.topLevel(of: html)
        for (index, node) in nodes.enumerated() {
            if node.isDiv(ofClass: "quote") { return (node.outer, node.inner) }
            let previous = index > 0 ? nodes[index - 1] : nil
            let header = previous.flatMap { previous -> String? in
                guard previous.name == "p", previous.outer.upperBound == node.outer.lowerBound else { return nil }
                return HTMLPlainText.text(of: String(html[previous.inner]))
            }
            var start: String.Index?
            if node.name == "blockquote", node.type == "cite" {
                start = header?.contains(" – ") == true ? previous?.outer.lowerBound : node.outer.lowerBound
            } else if node.name == "div", header?.hasPrefix("--------") == true {
                start = previous?.outer.lowerBound
            }
            if let start {
                let range = start..<node.outer.upperBound
                return (range, range)
            }
        }
        return nil
    }

    /// The first release put a "-- " paragraph in front of every rich signature.
    private static func droppingDelimiter(_ signature: String) -> String {
        let delimiter = "<p>-- </p>"
        return signature.hasPrefix(delimiter) ? String(signature.dropFirst(delimiter.count)) : signature
    }

    /// One closed element with no parent.
    private struct Node {
        var name: String
        var classes: [Substring]
        var type: String?
        var outer: Range<String.Index>
        var inner: Range<String.Index>

        func isDiv(ofClass name: Substring) -> Bool { self.name == "div" && classes.contains(name) }

        private struct Open {
            var tag: HTMLStartTag
            var start: String.Index
            var contentStart: String.Index
        }

        private static let void: Set<String> = [
            "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr",
        ]
        /// Block starts that end an open `<p>`, as a browser reads them.
        private static let closesParagraph: Set<String> = [
            "p", "div", "blockquote", "table", "ul", "ol", "h1", "h2", "h3", "h4", "h5", "h6", "figure",
        ]

        static func topLevel(of html: String) -> [Node] {
            var nodes: [Node] = []
            var stack: [Open] = []
            func close(at index: Int, contentEnd: String.Index, end: String.Index) {
                let open = stack[index]
                stack.removeSubrange(index...)
                guard stack.isEmpty else { return }
                let attribute = { (name: String) in open.tag.attributes.first { $0.name == name }?.value }
                nodes.append(
                    Node(
                        name: open.tag.name, classes: attribute("class")?.split(whereSeparator: \.isWhitespace) ?? [],
                        type: attribute("type")?.lowercased(), outer: open.start..<end,
                        inner: open.contentStart..<contentEnd))
            }
            var scanner = HTMLScanner(html)
            var start = scanner.index
            while let token = scanner.next() {
                switch token {
                case .startTag(let tag) where !void.contains(tag.name):
                    if stack.last?.tag.name == "p", closesParagraph.contains(tag.name) {
                        close(at: stack.count - 1, contentEnd: start, end: start)
                    }
                    stack.append(Open(tag: tag, start: start, contentStart: scanner.index))
                case .endTag(let name):
                    if let index = stack.lastIndex(where: { $0.tag.name == name }) {
                        close(at: index, contentEnd: start, end: scanner.index)
                    }
                default:
                    break
                }
                start = scanner.index
            }
            return nodes
        }
    }
}

/// Tables as lines of text, for the plain-text part: a line per row, a space between cells.
///
/// Run in front of `HTMLImporter`, which knows no tables. No table markup is left in the
/// output, so the result does not depend on what the importer does with it.
nonisolated enum TableText {
    private static let hidden: Set<String> = ["head", "script", "style", "title"]
    private static let dropped: Set<String> = ["tbody", "thead", "tfoot", "colgroup", "col", "figure", "img"]
    private static let lines: Set<String> = ["table", "tr", "caption", "div"]
    private static let blocks: Set<String> = ["p", "br", "li", "ul", "ol", "blockquote", "h1", "h2", "h3"]

    /// Markup without a table or a style sheet comes back untouched.
    static func flattened(_ html: String) -> String {
        guard ["<table", "<style"].contains(where: { html.range(of: $0, options: .caseInsensitive) != nil }) else {
            return html
        }
        var out = ""
        var tableDepth = 0
        var hiddenDepth = 0
        var lineHasText = false
        var needsSpace = false
        func startLine() {
            lineHasText = false
            needsSpace = false
        }
        var scanner = HTMLScanner(html)
        while let token = scanner.next() {
            switch token {
            case .comment:
                break
            case .startTag(let tag):
                if hidden.contains(tag.name) {
                    hiddenDepth += 1
                } else if lines.contains(tag.name) {
                    if tag.name == "table" { tableDepth += 1 }
                    // An end tag alone closes the open paragraph and leaves no empty one behind.
                    out += "</p>"
                    startLine()
                } else if tag.name == "td" || tag.name == "th" {
                    needsSpace = lineHasText
                } else if !dropped.contains(tag.name) {
                    out += "<\(tag.name)>"
                    if blocks.contains(tag.name) { startLine() }
                }
            case .endTag(let name):
                if hidden.contains(name) {
                    hiddenDepth = max(0, hiddenDepth - 1)
                } else if lines.contains(name) {
                    if name == "table" { tableDepth = max(0, tableDepth - 1) }
                    out += "</p>"
                    startLine()
                } else if name != "td", name != "th", !dropped.contains(name) {
                    out += "</\(name)>"
                    if blocks.contains(name) { startLine() }
                }
            case .text(let text):
                guard hiddenDepth == 0 else { continue }
                guard tableDepth > 0 else {
                    out += text
                    continue
                }
                // Source indentation inside a table is not content; a run of it is one space.
                let collapsed = text.replacingOccurrences(
                    of: #"[ \t\r\n]+"#, with: " ", options: .regularExpression)
                let content = collapsed.trimmingCharacters(in: CharacterSet(charactersIn: " "))
                guard !HTMLEntities.decode(content).allSatisfy(\.isWhitespace) else {
                    needsSpace = lineHasText
                    continue
                }
                if lineHasText, needsSpace || collapsed.hasPrefix(" ") { out += " " }
                out += content
                lineHasText = true
                needsSpace = collapsed.hasSuffix(" ")
            }
        }
        return out
    }
}
