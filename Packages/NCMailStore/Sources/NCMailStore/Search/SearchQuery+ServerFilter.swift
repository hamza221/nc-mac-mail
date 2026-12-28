// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

extension SearchQuery {
    /// This query as the `filter` of `GET /api/messages`, or nil when the server cannot help.
    ///
    /// The filter may match more than the query does, and never needs to match exactly: the
    /// hits are written to the mirror and the local query decides what the list shows. That
    /// is what makes the two gaps in the server's syntax harmless:
    ///
    /// - It joins several words with OR and matches each as a substring, so only the longest
    ///   word is sent.
    /// - `match:anyof` is what makes a word match the subject *or* a person, and it pulls
    ///   `from` and `to` into the same OR. With text in the field the sheet's Subject, From
    ///   and To are therefore left to the local query.
    ///
    /// Nil for a Body search, which the server answers with a live IMAP search
    /// ([ADR-0160](../../../../../docs/decisions/0160-search-asks-the-server-while-a-mailbox-is-incomplete.md)),
    /// and when only "To me" or tags are on, which have no equivalent here.
    public var serverFilter: String? {
        guard FTS5MatchExpression.build(from: parameters.body) == nil else { return nil }
        var tokens: [String] = []
        func add(_ key: String, _ value: String) {
            tokens.append("\(key):\(Self.escaped(value))")
        }

        if let word = FTS5MatchExpression.longestWord(in: text) {
            for key in ["subject", "from", "to"] { add(key, word) }
            add("match", "anyof")
        } else {
            if let word = FTS5MatchExpression.longestWord(in: parameters.subject) { add("subject", word) }
            if let from = Parameters.normalized(parameters.from) { add("from", from) }
            for address in Parameters.normalized(parameters.to) { add("to", address) }
        }
        for address in Parameters.normalized(parameters.cc) { add("cc", address) }
        for address in Parameters.normalized(parameters.bcc) { add("bcc", address) }
        if let after = parameters.sentAfter { add("start", String(after)) }
        // The server's end is inclusive and `sentBefore` is not.
        if let before = parameters.sentBefore { add("end", String(before - 1)) }
        if let flags {
            if flags.unreadOnly { add("is", "unread") }
            if flags.starredOnly { add("is", "starred") }
            if flags.importantOnly { add("is", "important") }
            if flags.withAttachmentsOnly { add("flags", "attachments") }
            if flags.mentionsMeOnly { add("mentions", "true") }
        }
        return tokens.isEmpty ? nil : tokens.joined(separator: " ")
    }

    /// The server splits the filter on spaces and each token on `:`, then URL-decodes the
    /// value, so everything but ASCII letters and digits is escaped.
    private static func escaped(_ value: String) -> String {
        value.utf8.map { byte in
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: String(UnicodeScalar(byte))
            default: String(format: "%%%02X", byte)
            }
        }
        .joined()
    }
}
