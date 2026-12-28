// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import GRDB
internal import NCMailCore

/// One contact in `contactSearch`, with its rows in `contactCategory`: the one place that
/// writes either, for the DAO and for the migration.
struct ContactSearchRow {
    var name: String
    var emails: String
    var organization: String
    var text: ContactSearchText

    static func name(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    func insert(_ db: Database, contactId: Int64) throws {
        let search = try db.cachedStatement(
            sql: """
                INSERT INTO contactSearch(
                    rowid, name, emails, organization, phones, categories, title, notes, related, phonetic)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """)
        try search.execute(arguments: [
            contactId, name, emails, organization, text.phones, text.categories.joined(separator: " "), text.title,
            text.notes, text.related, text.phonetic,
        ])
        guard !text.categories.isEmpty else { return }
        let category = try db.cachedStatement(sql: "INSERT INTO contactCategory (contactId, name) VALUES (?, ?)")
        for name in text.categories { try category.execute(arguments: [contactId, name]) }
    }
}
