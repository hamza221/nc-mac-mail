// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// The three address fields, in the order a send checks them.
nonisolated enum RecipientKind: CaseIterable, Hashable, Sendable {
    case to
    case cc
    case bcc

    var label: String {
        switch self {
        case .to: String(localized: "To")
        case .cc: String(localized: "Cc")
        case .bcc: String(localized: "Bcc")
        }
    }

    /// Names the field, because the message is also spoken away from it.
    func invalidMessage(_ addresses: [ComposerAddress]) -> String {
        let typed = addresses.map(\.formatted).joined(separator: ", ")
        return String(localized: "\(label): enter a valid email address instead of “\(typed)”.")
    }
}

/// What the composer window can move the keyboard focus to.
nonisolated enum ComposerField: Hashable, Sendable {
    case recipient(RecipientKind)
    case subject
}

/// The suggestions under a recipient field and the one Return would accept.
///
/// The highlight is a suggestion's id, never its position: the server's rows are merged into
/// the list while the user is reading it, and Return must not take whoever moved into place.
nonisolated struct RecipientSuggestionSelection: Equatable {
    /// How many the popover shows, and so how many the arrows can reach.
    static let visibleCount = 8

    private(set) var items: [RecipientSuggestion] = []
    private(set) var highlightedID: String?
    /// The first list for a term highlights its best match; later ones only keep it.
    private var highlightsFirst = true

    var highlighted: RecipientSuggestion? { items.first { $0.id == highlightedID } }

    /// The list on screen answers the previous term until ``replace(with:)``, so Return must
    /// not accept anything from it.
    mutating func termChanged() {
        highlightedID = nil
        highlightsFirst = true
    }

    mutating func replace(with suggestions: [RecipientSuggestion]) {
        items = Array(suggestions.prefix(Self.visibleCount))
        if highlightsFirst {
            highlightedID = items.first?.id
            highlightsFirst = items.isEmpty
        } else if highlighted == nil {
            highlightedID = nil
        }
    }

    mutating func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        highlightsFirst = false
        guard let current = items.firstIndex(where: { $0.id == highlightedID }) else {
            highlightedID = delta > 0 ? items.first?.id : items.last?.id
            return
        }
        highlightedID = items[(current + delta + items.count) % items.count].id
    }

    mutating func close() {
        items = []
        highlightedID = nil
        highlightsFirst = false
    }
}

extension RecipientSuggestion {
    /// The name and the address, which is what tells two namesakes apart.
    nonisolated var spokenName: String {
        if case .group = kind { return String(localized: "\(displayName), group") }
        guard let email, email != displayName else { return displayName }
        return "\(displayName), \(email)"
    }
}

/// How one address is drawn and spoken as a chip.
nonisolated struct RecipientChip: Equatable {
    enum Flag: Equatable {
        case external
        case invalid

        var text: String {
            switch self {
            case .external: String(localized: "External recipient")
            case .invalid: String(localized: "Not a valid address")
            }
        }
    }

    let text: String
    let help: String
    let spoken: String
    let removeLabel: String
    let flag: Flag?

    /// - Parameter ambiguousNames: from ``ambiguousNames(in:)``; those chips show the address.
    init(_ address: ComposerAddress, isExternal: Bool, ambiguousNames: Set<String> = []) {
        let flag: Flag? = !address.isValid ? .invalid : isExternal ? .external : nil
        self.flag = flag
        text = ambiguousNames.contains(address.displayName.lowercased()) ? address.formatted : address.displayName
        help = [address.email, flag?.text].compactMap(\.self).joined(separator: " – ")
        // A contact without a name has its address as one; once is enough.
        let name = address.label == address.email ? nil : address.label
        spoken = [name, address.email, flag?.text].compactMap(\.self).joined(separator: ", ")
        removeLabel = String(localized: "Remove \(name == nil ? address.email : address.formatted)")
    }

    /// Names, lowercased, that stand for more than one address.
    static func ambiguousNames(in addresses: [ComposerAddress]) -> Set<String> {
        var owner: [String: String] = [:]
        var ambiguous: Set<String> = []
        for address in addresses {
            let name = address.displayName.lowercased()
            if let known = owner[name], known != address.key { ambiguous.insert(name) }
            owner[name] = address.key
        }
        return ambiguous
    }
}
