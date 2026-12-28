// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// What a card adds to the contact search besides the name, the addresses and the organisation,
/// which the store has in columns of its own.
public struct ContactSearchText: Sendable, Equatable {
    /// Every number as its digits, once from each digit on, because an index finds the beginning
    /// of a word and people remember the end of a number: `4930123456 930123456 30123456 …`.
    public var phones = ""
    /// The contact groups, by name.
    public var categories: [String] = []
    public var title = ""
    public var notes = ""
    /// Related people and the line manager, by name. A `urn:uuid:` is nobody's search.
    public var related = ""
    public var phonetic = ""

    public init() {}

    /// From a card's text; empty when it does not parse.
    public init(vcard: String) {
        self = (try? VCardParser.parse(vcard).first).map(Self.init(card:)) ?? Self()
    }

    public init(card: VCard) {
        var seen: Set<Substring> = []
        let ends = card.properties("TEL").map { Self.phoneDigits($0.decodedValue()) }.flatMap(Self.suffixes)
        phones = ends.filter { seen.insert($0).inserted }.joined(separator: " ")
        categories = card.categories.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        title = card.title ?? ""
        notes = card.note ?? ""
        let people = card.properties("RELATED").map { $0.decodedValue() }
            .filter { !$0.lowercased().hasPrefix("urn:") }
        related = (people + [card.manager?.name ?? ""]).filter { !$0.isEmpty }.joined(separator: " ")
        phonetic = [card.phoneticFirstName, card.phoneticLastName].compactMap { $0 }.joined(separator: " ")
    }

    /// `+49 (0)30 123-456` as `4930123456`. Also for what the user types.
    public static func phoneDigits(_ number: String) -> String {
        var text = number[...]
        // tel:+1-555-0100;ext=12
        if text.lowercased().hasPrefix("tel:") { text = text.dropFirst(4).prefix { $0 != ";" } }
        let isInternational = text.drop { $0 == " " }.hasPrefix("+") || text.hasPrefix("00")
        let national = isInternational ? text.replacingOccurrences(of: "(0)", with: "") : String(text)
        return national.compactMap(\.wholeNumberValue).filter { $0 < 10 }.map(String.init).joined()
    }

    /// Two digits are the least anybody searches for. No number has more than 15; the rest of a
    /// longer one is an extension, or no number.
    private static func suffixes(of digits: String) -> [Substring] {
        let digits = digits.prefix(24)
        guard digits.count > 2 else { return digits.isEmpty ? [] : [digits] }
        return (0...(digits.count - 2)).map { digits.dropFirst($0) }
    }
}
