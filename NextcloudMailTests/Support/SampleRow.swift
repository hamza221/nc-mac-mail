// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import Testing

@testable import NextcloudMail

/// A list row built in memory, for tests of what a row says about it. `MessageRow` has no
/// public initialiser — the store decodes it from a query — so this decodes one too.
enum SampleRow {
    static func make(_ overrides: [String: Any] = [:]) throws -> MessageRow {
        var columns: [String: Any] = [
            "id": 1, "remoteId": 1, "mailboxId": 1, "accountId": 1,
            "senderEmail": "sookie@dragonfly.example", "senderName": "Sookie", "sentAt": 1_700_000_000,
            "isSeen": true, "isFlagged": false, "isAnswered": false, "isImportant": false, "isDraft": false,
            "isEncrypted": false, "hasAttachments": false, "bodyState": "present",
            "threadCount": 1, "threadUnreadCount": 0,
        ]
        columns.merge(overrides) { _, new in new }
        return try JSONDecoder().decode(MessageRow.self, from: JSONSerialization.data(withJSONObject: columns))
    }

    /// How a row speaks the date of ``make(_:)``.
    static var spokenDate: String {
        Date(timeIntervalSince1970: 1_700_000_000).formatted(date: .abbreviated, time: .shortened)
    }
}
