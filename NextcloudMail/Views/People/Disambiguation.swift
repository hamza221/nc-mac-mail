// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore

/// Names for a list of things to choose from, so that no two choices read or sound the same.
///
/// An item's `detail` always shows. Each of `extras` is added only where items are still
/// identical and it tells them apart; items nothing tells apart are numbered.
nonisolated enum Disambiguation {
    struct Item: Equatable, Sendable {
        var name: String
        var detail: String?
        var extras: [String?]
    }

    struct Label: Equatable, Sendable {
        let name: String
        let detail: String?

        var text: String { detail.map { "\(name) (\($0))" } ?? name }
    }

    static func labels(_ items: [Item]) -> [Label] {
        var details = items.map { item in item.detail.map { [$0] } ?? [] }

        func identical() -> [[Int]] {
            Dictionary(grouping: items.indices) { index in
                ([items[index].name] + details[index]).joined(separator: "\n").lowercased()
            }
            .values.filter { $0.count > 1 }
        }

        for round in 0..<(items.map(\.extras.count).max() ?? 0) {
            for group in identical() {
                let values = group.map { round < items[$0].extras.count ? items[$0].extras[round] : nil }
                guard Set(values.map { $0?.lowercased() }).count > 1 else { continue }
                for (index, value) in zip(group, values) {
                    if let value { details[index].append(value) }
                }
            }
        }
        for group in identical() {
            for (position, index) in group.enumerated() {
                details[index].append(String(localized: "\(position + 1) of \(group.count)"))
            }
        }
        return zip(items, details).map { item, detail in
            Label(name: item.name, detail: detail.isEmpty ? nil : detail.joined(separator: ", "))
        }
    }
}

nonisolated extension Disambiguation.Item {
    /// A contact by its email address, else its phone number, else its organisation; then,
    /// against a namesake, its address book and whatever else the card has.
    static func contact(
        name: String?, emails: [String], phones: [String], organization: String?, bookName: String?
    ) -> Self {
        let name = name.flatMap { $0.isEmpty ? nil : $0 }
        // A card named after its address or its organisation says nothing more by repeating it.
        let facts = (emails + phones + [organization].compactMap { $0 }).filter {
            !$0.isEmpty && $0.caseInsensitiveCompare(name ?? "") != .orderedSame
        }
        return Self(
            name: name ?? String(localized: "Unnamed contact"), detail: facts.first,
            extras: [bookName] + facts.dropFirst().map(Optional.some))
    }

    static func contact(_ record: ContactRecord, bookName: String?) -> Self {
        let card = try? VCardParser.parse(record.vcard).first
        let parts = [record.givenName, record.familyName].compactMap { $0 }.filter { !$0.isEmpty }
        return contact(
            name: record.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? parts.joined(separator: " "),
            emails: card?.emails.map(\.value) ?? [], phones: card?.phones.map(\.value) ?? [],
            organization: record.organization, bookName: bookName)
    }
}
