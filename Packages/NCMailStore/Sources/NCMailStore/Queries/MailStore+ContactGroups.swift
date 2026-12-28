// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import GRDB
internal import NCMailCore

/// A contact group and how many people are in it.
public struct ContactCategoryCount: Sendable, Equatable {
    public var name: String
    public var count: Int

    public init(name: String, count: Int) {
        self.name = name
        self.count = count
    }
}

/// Groups in the sense of web Contacts: words on a card (ADR-0154). `KIND:group` cards are not
/// people, so they are neither counted nor "without a group".
extension MailStore {
    /// Every group of a login's shown address books, with its number of people, by name.
    public func observeContactCategoryCounts(loginId: Int64) -> StoreObservation<[ContactCategoryCount]> {
        observation { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT g.name, count(*)
                      FROM contactCategory g
                      JOIN contact c ON c.id = g.contactId
                      JOIN addressBook b ON b.id = c.addressBookId
                     WHERE b.loginId = ? AND b.isEnabled AND NOT c.isGroup
                     GROUP BY g.name
                     ORDER BY g.name COLLATE NOCASE, g.name
                    """,
                arguments: [loginId]
            ).map { ContactCategoryCount(name: $0[0], count: $0[1]) }
        }
    }

    /// The people of a login's shown address books who are in no group: the "Not grouped"
    /// scope, and by its size the count beside it. Ids, because the list has the cards.
    public func observeUngroupedContactIds(loginId: Int64) -> StoreObservation<Set<Int64>> {
        observation { db in
            try Int64.fetchSet(
                db,
                sql: """
                    SELECT c.id
                      FROM contact c
                      JOIN addressBook b ON b.id = c.addressBookId
                     WHERE b.loginId = ? AND b.isEnabled AND NOT c.isGroup
                       AND NOT EXISTS (SELECT 1 FROM contactCategory g WHERE g.contactId = c.id)
                    """,
                arguments: [loginId]
            )
        }
    }

    /// The contact list's search: every word, as the beginning of a word anywhere in what
    /// ``ContactSearchText`` and the name, address and organisation columns hold. Text that is a
    /// phone number is also looked for as one, whatever separators either side has.
    ///
    /// Not for choosing a recipient; that is ``contactSuggestions(matching:loginId:limit:)``.
    public func contactIds(matching text: String, loginId: Int64) async throws -> Set<Int64> {
        guard let match = Self.contactSearchExpression(text) else { return [] }
        return try await dbQueue.read { db in
            try Int64.fetchSet(
                db,
                sql: """
                    SELECT c.id
                      FROM contactSearch
                      JOIN contact c ON c.id = contactSearch.rowid
                      JOIN addressBook b ON b.id = c.addressBookId
                     WHERE contactSearch MATCH ? AND b.loginId = ? AND b.isEnabled
                    """,
                arguments: [match, loginId]
            )
        }
    }

    static func contactSearchExpression(_ text: String) -> String? {
        guard let words = prefixMatchExpression(text) else { return nil }
        guard text.allSatisfy({ $0.isWholeNumber || " \u{a0}+-()/.".contains($0) }) else { return words }
        // 030… and 0049 30… are +49 30… with another beginning; the rest is the same number.
        let digits = ContactSearchText.phoneDigits(text).drop { $0 == "0" }
        return digits.count < 2 ? words : "(\(words)) OR phones : \"\(digits)\"*"
    }
}
