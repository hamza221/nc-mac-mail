// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore

/// What a group action does to the groups of one contact. A group is only a value on its members'
/// cards (ADR-0154), so this is all there is to creating, filling, renaming and removing one.
nonisolated enum ContactGroupChange: Equatable, Sendable {
    case add([String])
    case remove(String)
    /// To a name that exists, this joins the two groups.
    case rename(String, to: String)

    /// The groups afterwards, or nil when the contact needs no change.
    func groups(from old: [String]) -> [String]? {
        let new =
            switch self {
            case .add(let names): old + names.filter { !old.contains($0) }
            case .remove(let name): old.filter { $0 != name }
            case .rename(let name, let other): old.map { $0 == name ? other : $0 }
            }
        return new == old ? nil : new
    }

    /// A typed or pasted name as one line. Only control characters go: format characters hold
    /// some emoji together.
    static func cleaned(_ name: String) -> String {
        let spaced = name.map { character in
            character.isNewline || character.unicodeScalars.contains { $0.properties.generalCategory == .control }
                ? " " : character
        }
        return String(spaced).trimmingCharacters(in: .whitespaces)
    }
}

/// Some contacts, by whether their address book lets us change them.
nonisolated struct ContactsByRight: Equatable, Sendable {
    let writable: [ContactEntry]
    let readOnly: [ContactEntry]
    /// Those that can be deleted: Recently contacted lets go of contacts nobody can edit.
    let removable: [ContactEntry]

    init(_ entries: [ContactEntry], books: [AddressBookRecord]) {
        let ids = Self.writableBooks(books)
        writable = entries.filter { ids.contains($0.record.addressBookId) }
        readOnly = entries.filter { !ids.contains($0.record.addressBookId) }
        let open = Set(books.filter(\.canRemoveCards).compactMap(\.id))
        removable = entries.filter { open.contains($0.record.addressBookId) }
    }

    static func writableBooks(_ books: [AddressBookRecord]) -> Set<Int64> {
        Set(books.filter { !$0.isReadOnly && !ContactsListing.isRecentlyContacted($0) }.compactMap(\.id))
    }
}

/// A message to a group: one address for each member, and who has none.
nonisolated struct ContactGroupMail: Equatable, Sendable {
    enum Field: String, Sendable {
        case to
        case bcc
    }

    let field: Field
    private(set) var recipients: [String] = []
    private(set) var withoutAddress: [String] = []

    init(_ members: [ContactEntry], field: Field, order: ContactsSortOrder) {
        self.field = field
        for member in ContactsListing.sorted(members, order: order) {
            // The display name and not the list's "Kim, Lane": this is how the mail greets them.
            let name = member.displayName(order: .displayName)
            guard let address = member.preferredEmail else {
                withoutAddress.append(name.isEmpty ? String(localized: "No name") : name)
                continue
            }
            // Quoted, so that a comma in a name does not make two people of it.
            let label = name.filter { $0 != "\"" }
            recipients.append(label.isEmpty ? "<\(address)>" : "\"\(label)\" <\(address)>")
        }
    }

    /// Nil when nobody has an address.
    var mailto: URL? {
        guard !recipients.isEmpty else { return nil }
        // Stricter than a query needs: `&`, `+` and `=` in a name or an address stay what they are.
        let list = recipients.joined(separator: ",").addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        return list.flatMap { URL(string: "mailto:?\(field.rawValue)=\($0)") }
    }

    /// "Zack, Kirk and 3 more", for a question that must not grow without end.
    var namesWithoutAddress: String {
        let shown = 8
        guard withoutAddress.count > shown + 1 else { return withoutAddress.formatted(.list(type: .and)) }
        let rest = String(localized: "\(withoutAddress.count - shown) more")
        return (withoutAddress.prefix(shown) + [rest]).formatted(.list(type: .and))
    }
}
