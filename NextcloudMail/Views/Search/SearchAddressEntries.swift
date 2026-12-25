// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore

/// The sheet's four address fields, in the order they are drawn.
nonisolated enum SearchAddressKind: CaseIterable, Hashable {
    case from
    case to
    case cc
    case bcc

    var title: String {
        switch self {
        case .from: String(localized: "From")
        case .to: String(localized: "To")
        case .cc: String(localized: "Cc")
        case .bcc: String(localized: "Bcc")
        }
    }

    /// What the field says about text it cannot use.
    var errorMessage: String {
        self == .from
            ? String(localized: "Enter one complete email address, such as name@example.com.")
            : String(localized: "Enter complete email addresses, such as name@example.com.")
    }
}

/// The text typed into the address fields and not yet part of the query.
///
/// Held by the sheet rather than by each field, so Search can see an address the reader typed
/// and left with Tab instead of Return. Addresses match exactly, so an incomplete one is an
/// error to correct and not a narrower search.
nonisolated struct SearchAddressEntries: Equatable {
    private var texts: [SearchAddressKind: String] = [:]
    /// The fields whose text was refused and has not been edited since.
    private(set) var invalid: Set<SearchAddressKind> = []

    subscript(kind: SearchAddressKind) -> String {
        get { texts[kind] ?? "" }
        set {
            guard newValue != self[kind] else { return }
            texts[kind] = newValue
            invalid.remove(kind)
        }
    }

    /// Moves one field's text into `parameters`, or keeps it and marks the field invalid.
    @discardableResult
    mutating func commit(_ kind: SearchAddressKind, into parameters: inout SearchQuery.Parameters) -> Bool {
        let text = self[kind]
        guard !text.allSatisfy(\.isWhitespace) else {
            self[kind] = ""
            return true
        }
        let parsed = AddressParser.parseList(text)
        guard !parsed.isEmpty, parsed.allSatisfy(\.isValid), kind != .from || parsed.count == 1 else {
            invalid.insert(kind)
            return false
        }
        self[kind] = ""
        for address in parsed { parameters.add(address.email, to: kind) }
        return true
    }

    /// Commits every field; the ones that need correcting, in the order they are drawn.
    mutating func commitAll(into parameters: inout SearchQuery.Parameters) -> [SearchAddressKind] {
        var refused: [SearchAddressKind] = []
        for kind in SearchAddressKind.allCases where !commit(kind, into: &parameters) { refused.append(kind) }
        return refused
    }
}

nonisolated extension SearchQuery.Parameters {
    /// One field's addresses. From is one address at most, kept as an optional in the query
    /// and as a list of zero or one here so it shares the address field.
    subscript(kind: SearchAddressKind) -> [String] {
        get {
            switch kind {
            case .from: from.map { [$0] } ?? []
            case .to: to
            case .cc: cc
            case .bcc: bcc
            }
        }
        set {
            switch kind {
            case .from: from = newValue.last
            case .to: to = newValue
            case .cc: cc = newValue
            case .bcc: bcc = newValue
            }
        }
    }

    /// Adds an address unless the field has it already. A new From replaces the old one.
    mutating func add(_ address: String, to kind: SearchAddressKind) {
        guard !self[kind].contains(where: { $0.lowercased() == address.lowercased() }) else { return }
        self[kind].append(address)
    }
}
