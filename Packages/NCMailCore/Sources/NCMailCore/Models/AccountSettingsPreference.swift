// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// The web client's `account-settings` preference: one JSON array per Nextcloud user, an
/// object per account, `[{"accountId": 7, "collapsed": true, "folded": false}]`.
///
/// It holds navigation state the web keeps on the server rather than in the browser, so the
/// fold of an account follows the user from the web to this app and back
/// (nextcloud/mail#13736). `accountId` is the server's account id -- `AccountRecord.remoteId`,
/// not the mirror's own id. Every save sends the whole array, so a rewrite keeps every entry
/// and every key it does not change: `collapsed` belongs to the web's "Show all folders", and
/// a key a newer web client adds must survive this app writing the array back.
public struct AccountSettingsPreference: Sendable, Hashable {
    public static let key = "account-settings"

    private var entries: [AnyJSON]

    /// `nil` and anything that is not a JSON array read as "no settings yet": a user who never
    /// toggled anything has a null preference, and the web treats both the same way.
    public init(json: String?) {
        guard
            let data = json?.data(using: .utf8),
            case .array(let entries) = try? JSONDecoder().decode(AnyJSON.self, from: data)
        else {
            self.entries = []
            return
        }
        self.entries = entries
    }

    /// The web's `account.folded ?? false`.
    public func isFolded(remoteAccountId: Int64) -> Bool {
        guard let index = index(of: remoteAccountId), case .bool(let folded) = entries[index].objectValue?["folded"]
        else { return false }
        return folded
    }

    /// The array with this account's `folded` set, appending an entry when the account has none.
    public func settingFolded(_ folded: Bool, remoteAccountId: Int64) -> AccountSettingsPreference {
        var copy = self
        if let index = index(of: remoteAccountId), var object = entries[index].objectValue {
            object["folded"] = .bool(folded)
            copy.entries[index] = .object(object)
        } else {
            copy.entries.append(.object(["accountId": .int(Int(remoteAccountId)), "folded": .bool(folded)]))
        }
        return copy
    }

    /// The value `PUT /api/preferences/account-settings` sends: the array as JSON text, the
    /// same string the web's `JSON.stringify(allAccountSettings)` produces. Sorted keys so an
    /// unchanged array always encodes to the same text, which is what lets the caller skip a
    /// write that changes nothing.
    public var jsonText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Encoding a tree of `AnyJSON` cannot fail: every case maps to a JSON value.
        guard let data = try? encoder.encode(AnyJSON.array(entries)) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    private func index(of remoteAccountId: Int64) -> Int? {
        entries.firstIndex { entry in
            guard case .int(let id) = entry.objectValue?["accountId"] else { return false }
            return Int64(id) == remoteAccountId
        }
    }
}
