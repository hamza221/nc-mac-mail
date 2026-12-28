// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

extension SharedInbox {
    /// Whether an item has a calendar file in it, without taking the item.
    static func holdsCalendarFile(itemId: String, inbox: URL) -> Bool {
        let file = inbox.appendingPathComponent(itemId, isDirectory: true).appendingPathComponent("item.json")
        guard let data = try? Data(contentsOf: file), let item = try? JSONDecoder().decode(Item.self, from: data)
        else { return false }
        return item.files.contains {
            SystemLink.calendarFileExtensions.contains(($0.name as NSString).pathExtension.lowercased())
        }
    }
}
