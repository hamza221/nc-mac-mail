// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import Observation

/// Places to suggest: the addresses of the mirrored contacts.
@MainActor
@Observable
final class EventPlaces {
    nonisolated struct Place: Identifiable, Hashable, Sendable {
        /// The contact's.
        let name: String
        /// On one line.
        let address: String
        var id: String { name + "\n" + address }
    }

    private(set) var all: [Place] = []
    @ObservationIgnored private var isLoaded = false

    private static let shown = 5

    /// Reads them once per editor, when the field is first used.
    func load(from store: MailStore) async {
        guard !isLoaded else { return }
        isLoaded = true
        var cards: [(String, String)] = []
        for login in (try? await store.logins()) ?? [] {
            guard let id = login.id, let books = try? await store.addressBooks(loginId: id) else { continue }
            for book in books where book.isEnabled {
                guard let bookId = book.id, let contacts = try? await store.contacts(addressBookId: bookId) else {
                    continue
                }
                cards += contacts.map { ($0.displayName ?? "", $0.vcard) }
            }
        }
        all = await Self.places(in: cards)
    }

    @concurrent
    nonisolated static func places(in cards: [(String, String)]) async -> [Place] {
        var seen: Set<Place> = []
        return cards.flatMap { name, text -> [Place] in
            // Most cards have no address, and reading a card costs more than looking for one.
            guard text.range(of: "ADR", options: .caseInsensitive) != nil, let card = try? VCardParser.parse(text).first
            else { return [] }
            return card.addresses.map { Place(name: name, address: line($0)) }
        }
        .filter { !$0.address.isEmpty && seen.insert($0).inserted }
    }

    nonisolated private static func line(_ address: VCardAddress) -> String {
        let city = [address.postalCode, address.locality].filter { !$0.isEmpty }.joined(separator: " ")
        return [address.street, address.extended, city, address.region, address.country]
            .map { $0.replacingOccurrences(of: "\n", with: ", ").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Those whose name or address has every word that was typed.
    func matching(_ text: String) -> [Place] {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        let found = all.lazy.filter { place in
            place.address != text
                && words.allSatisfy {
                    place.id.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                }
        }
        return Array(found.prefix(Self.shown))
    }
}
