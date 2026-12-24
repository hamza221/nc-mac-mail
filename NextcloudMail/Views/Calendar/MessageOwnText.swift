// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// What the sender of a message wrote themselves: no quoted messages, no signature, no links.
///
/// A date is looked for in this. The one in "On 14 January Sookie wrote:" is when Sookie wrote.
nonisolated enum MessageOwnText {
    /// Enough for any letter, and a bound on what the date detector costs on a newsletter.
    static let limit = 20_000

    static func text(html: String?, plain: String?) -> String {
        if let html, !html.isEmpty { return clean(HTMLPlainText.text(of: withoutQuotes(html))) }
        return clean(plain ?? "")
    }

    /// The lines before anything that ends a letter, without the quoted ones.
    static func clean(_ text: String) -> String {
        var text = String(text.prefix(limit)).replacingOccurrences(of: "\r\n", with: "\n")
        for pattern in [linkPattern, attributionPattern] {
            text = text.replacingOccurrences(of: pattern, with: "\n", options: .regularExpression)
        }
        var lines: [Substring] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "--" || trimmed == "—" || matches(trimmed, originalPattern) { break }
            if trimmed.hasPrefix(">") || matches(trimmed, headerPattern) { continue }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// Quotes and signatures that say in the markup what they are.
    private static func withoutQuotes(_ html: String) -> String {
        var output = ""
        var skipped: (name: String, depth: Int)?
        var scanner = HTMLScanner(html)
        while output.utf8.count < limit * 10, let token = scanner.next() {
            switch token {
            case .startTag(let tag):
                if let open = skipped {
                    if open.name == tag.name, !tag.isSelfClosing { skipped = (open.name, open.depth + 1) }
                } else if isQuote(tag), !tag.isSelfClosing {
                    skipped = (tag.name, 1)
                } else {
                    output += "<\(tag.name)>"
                }
            case .endTag(let name):
                if let open = skipped {
                    if open.name == name { skipped = open.depth == 1 ? nil : (name, open.depth - 1) }
                } else {
                    output += "</\(name)>"
                }
            case .text(let text): if skipped == nil { output += text }
            case .comment: continue
            }
        }
        return output
    }

    private static func isQuote(_ tag: HTMLStartTag) -> Bool {
        if tag.name == "blockquote" { return true }
        let classes = tag.attributes.first { $0.name == "class" }?.value?.lowercased() ?? ""
        return ["gmail_quote", "gmail_signature", "moz-signature", "moz-cite-prefix", "yahoo_quoted"]
            .contains(where: classes.contains)
    }

    private static func matches(_ line: String, _ pattern: String) -> Bool {
        line.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let linkPattern = #"(https?://|www\.)\S+"#

    /// "On Thu, 14 Jan 2027 at 10:00, Sookie wrote:", which mail clients break over two lines.
    private static let attributionPattern =
        #"(?m)^[ \t]*(On|Am|Le|El|Op)\b(?:[^\n]|\n(?!\n)){4,240}?(wrote|schrieb[^\n:]*|a écrit|escribió|schreef[^\n:]*)[ \u00A0]*:[ \t]*$"#

    /// "-----Original Message-----", and everything after it is somebody's quoted letter.
    private static let originalPattern =
        #"^-{2,}\s*(original message|ursprüngliche nachricht|message d.origine|original appointment)\s*-{2,}$"#

    /// The headers a client writes above a letter it forwards or quotes.
    private static let headerPattern =
        #"^\*?(date|sent|datum|gesendet|envoyé|enviado|fecha|verzonden)\*?\s*:"#
}
