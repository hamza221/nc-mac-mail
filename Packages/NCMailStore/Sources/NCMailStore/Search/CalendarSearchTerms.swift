// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// What somebody typed to find events: **any** of the words, anywhere in the text, as in the web
/// calendar (ADR-0207). Case and accents do not matter.
///
/// Not an FTS5 expression. The grid filters occurrences in memory and the mirror is searched for the
/// rest, and one rule has to say yes to the same events in both. "oard" finds "Board" on the web,
/// which a word index cannot do.
public struct CalendarSearchTerms: Hashable, Sendable {
    private let terms: [String]

    /// Nil when there is no word in `text`.
    public init?(_ text: String) {
        terms = Self.folded(text).split(whereSeparator: \.isWhitespace).map(String.init)
        if terms.isEmpty { return nil }
    }

    public func matches(_ fields: some Sequence<String?>) -> Bool {
        fields.contains { field in
            guard let field, !field.isEmpty else { return false }
            var text = Self.folded(field)
            return text.withUTF8 { text in terms.contains { Self.contains(text, $0) } }
        }
    }

    /// By bytes: both sides are folded, and comparing characters took 600 ms for 10,000 events.
    private static func contains(_ text: UnsafeBufferPointer<UInt8>, _ term: String) -> Bool {
        var term = term
        return term.withUTF8 { memmem(text.baseAddress, text.count, $0.baseAddress, $0.count) != nil }
    }

    /// How many of the words are somewhere in `fields`, to put the best match first.
    public func count(in fields: some Sequence<String?>) -> Int {
        let texts = fields.compactMap { $0.map(Self.folded) }
        return terms.count { term in texts.contains { $0.contains(term) } }
    }

    private static func folded(_ text: String) -> String {
        // Most text is ASCII, and Foundation's folding costs ten times as much.
        guard !text.utf8.allSatisfy({ $0 < 0x80 }) else { return text.lowercased() }
        return text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
