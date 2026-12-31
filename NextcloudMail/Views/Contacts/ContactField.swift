// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// What a contact can have beyond its name, title and organisation, in the order web Contacts shows it
/// (`fieldOrder` of its `rfcProps.js`).
nonisolated enum ContactField: String, CaseIterable, Identifiable, Sendable {
    case phone = "TEL"
    case email = "EMAIL"
    case cloud = "CLOUD"
    case address = "ADR"
    case birthday = "BDAY"
    case website = "URL"
    case social = "X-SOCIALPROFILE"
    case manager = "X-MANAGERSNAME"
    case birthplace = "BIRTHPLACE"
    case anniversary = "ANNIVERSARY"
    case deathDate = "DEATHDATE"
    case deathplace = "DEATHPLACE"
    case detailedName = "N"
    case nickname = "NICKNAME"
    case phoneticFirstName = "X-PHONETIC-FIRST-NAME"
    case phoneticLastName = "X-PHONETIC-LAST-NAME"
    case gender = "GENDER"
    case pronouns = "PRONOUNS"
    case messenger = "IMPP"
    case location = "GEO"
    case note = "NOTE"
    case language = "LANG"
    case related = "RELATED"
    case relationship = "RELATIONSHIP"
    case timeZone = "TZ"

    var id: String { rawValue }

    /// The field as a list of lines, for what a card can have several of.
    var rows: VCardField? { VCardField(rawValue: rawValue) }

    init(_ field: VCardField) {
        self =
            switch field {
            case .email: .email
            case .phone: .phone
            case .address: .address
            case .url: .website
            case .messenger: .messenger
            case .social: .social
            case .related: .related
            case .cloud: .cloud
            case .location: .location
            case .pronouns: .pronouns
            case .language: .language
            }
    }

    /// What **Add more info** offers first: the web's `primary` fields.
    static let common: [ContactField] = [
        .phone, .email, .cloud, .address, .birthday, .website, .social, .manager, .note,
    ]

    /// The rest, by name, as the web sorts them.
    static var more: [ContactField] {
        allCases.filter { !common.contains($0) }.sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    /// The fields a new contact starts with: the web's `default` ones.
    static let starting: [ContactField] = [.phone, .email, .address, .note]

    var title: String {
        switch self {
        case .phone: String(localized: "Phone")
        case .email: String(localized: "Email")
        case .cloud: String(localized: "Federated Cloud ID")
        case .address: String(localized: "Address")
        case .birthday: String(localized: "Birthday")
        case .website: String(localized: "Website")
        case .social: String(localized: "Social network")
        case .manager: String(localized: "Line manager")
        case .birthplace: String(localized: "Place of birth")
        case .anniversary: String(localized: "Anniversary")
        case .deathDate: String(localized: "Date of death")
        case .deathplace: String(localized: "Place of death")
        case .detailedName: String(localized: "Detailed name")
        case .nickname: String(localized: "Nickname")
        case .phoneticFirstName: String(localized: "Phonetic first name")
        case .phoneticLastName: String(localized: "Phonetic last name")
        case .gender: String(localized: "Gender")
        case .pronouns: String(localized: "Pronouns")
        case .messenger: String(localized: "Instant messaging")
        case .location: String(localized: "Location")
        case .note: String(localized: "Notes")
        case .language: String(localized: "Spoken languages")
        case .related: String(localized: "Related contacts")
        case .relationship: String(localized: "Relationship to you")
        case .timeZone: String(localized: "Time zone")
        }
    }
}

extension ContactChoice {
    /// ``name`` is the web's English text; this is what the screen shows.
    nonisolated var title: String { String(localized: String.LocalizationValue(name)) }
}

/// The type or label of one line, as the menu beside it offers it.
nonisolated enum ContactRowType: Hashable, Sendable {
    case none
    /// One of the web's choices, by its id.
    case choice(String)
    /// Types the web has no name for, shown as the card has them.
    case written(VCardTypeSet)
    /// A label of the user's own.
    case label

    struct Option: Hashable, Identifiable, Sendable {
        let id: ContactRowType
        let title: String
    }

    init(of row: VCardRow) {
        if row.label != nil {
            self = .label
        } else if row.types.isEmpty {
            self = .none
        } else if let best = ContactChoice.best(for: row.types, in: row.field.typeChoices) {
            self = .choice(best.id)
        } else {
            self = .written(row.types)
        }
    }

    /// The name of a line's type: the web's, else the types as written; nil without any.
    static func name(of row: VCardRow) -> String? {
        if let label = row.label { return label.isEmpty ? nil : label }
        guard !row.types.isEmpty else { return nil }
        return ContactChoice.best(for: row.types, in: row.field.typeChoices)?.title ?? written(row.types)
    }

    private static func written(_ types: VCardTypeSet) -> String {
        types.values.map(\.localizedCapitalized).joined(separator: ", ")
    }

    /// The web lists some names twice, once for each way to write them. Here a name is there once, and the
    /// line keeps the way it was written.
    static func options(for row: VCardRow) -> [Option] {
        let current = ContactRowType(of: row)
        var options: [Option] = []
        // The web cannot take a type away again. Where it offers none at all, that has to be possible.
        if current == .none || row.field.typeChoices.isEmpty {
            options.append(Option(id: .none, title: String(localized: "No type")))
        }
        if case .written(let types) = current { options.append(Option(id: current, title: written(types))) }
        for choice in row.field.typeChoices {
            let option = Option(id: .choice(choice.id), title: choice.title)
            if let same = options.firstIndex(where: { $0.title == option.title }) {
                if option.id == current { options[same] = option }
            } else {
                options.append(option)
            }
        }
        // The label itself is in the field beside the menu.
        let label = current == .label ? String(localized: "Custom label") : String(localized: "Custom label…")
        options.append(Option(id: .label, title: label))
        return options
    }

    func apply(to row: inout VCardRow) {
        guard self != ContactRowType(of: row) else { return }
        switch self {
        case .none: row.choose(VCardTypeSet())
        case .choice(let id): row.choose(VCardTypeSet(id))
        case .written(let types): row.choose(types)
        case .label: row.choose(label: "")
        }
    }

    /// Coordinates, pronouns and languages have no types on the web; a line that came with one keeps its menu.
    static func isOffered(for row: VCardRow) -> Bool {
        !row.field.typeChoices.isEmpty || row.field == .url || row.label != nil || !row.types.isEmpty
    }
}

/// What is an address, a website and a link. A card can come from anybody: a shared address book holds
/// other people's input.
nonisolated enum ContactLinks {
    /// A website to open. Without a scheme it gets `https://`; with any other than the two of the web it is
    /// no website, and stays text.
    static func website(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if let url = web(text) { return url }
        // Up to the path: a host with a dot, and perhaps a port. `javascript:…` has no dot before its colon,
        // and `mailto:me@example.org` no port after it.
        let host = text.prefix { !"/?#".contains($0) }.split(separator: ":", omittingEmptySubsequences: false)
        guard let name = host.first, isHost(String(name)), host.count <= 2,
            host.count == 1 || !host[1].isEmpty && host[1].allSatisfy(\.isNumber)
        else { return nil }
        return web("https://" + text)
    }

    /// Only what says itself that it is a page. A handle such as `@ada` is none.
    static func web(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard ["https://", "http://"].contains(where: { text.lowercased().hasPrefix($0) }),
            !text.contains(where: \.isWhitespace), let url = URL(string: text), url.host()?.isEmpty == false
        else { return nil }
        return url
    }

    static func mailto(_ email: String) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = email
        return components.url
    }

    static func tel(_ number: String) -> URL? {
        let digits = number.filter { $0.isASCII && ($0.isNumber || $0 == "+") }
        return digits.isEmpty ? nil : URL(string: "tel:" + digits)
    }

    static func isEmail(_ text: String) -> Bool {
        guard let at = text.lastIndex(of: "@") else { return false }
        let name = text[..<at]
        return !name.isEmpty && name.count <= 64 && !name.contains { $0.isWhitespace || "@<>()[],;:\\\"".contains($0) }
            && !name.hasPrefix(".") && !name.hasSuffix(".") && !name.contains("..")
            && isHost(String(text[text.index(after: at)...]))
    }

    /// A name with a dot in it, in any script.
    private static func isHost(_ text: String) -> Bool {
        let labels = text.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && text.count <= 253
            && labels.allSatisfy { label in
                !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                    && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
            }
            && labels.last?.contains(where: \.isLetter) == true
    }

    /// The first Nextcloud profile on the card.
    static func profile(_ card: VCard) -> URL? {
        card.rows(.social).lazy.filter { $0.types.contains("NEXTCLOUD") }.compactMap { web($0.value) }.first
    }

    /// A conversation with an account, which Talk makes when there is none.
    static func talk(with userId: String, on server: URL) -> URL? {
        userId.addingPercentEncoding(withAllowedCharacters: .alphanumerics).flatMap {
            CalendarWebLinks.page("spreed/?callUser=\($0)", on: server)
        }
    }

    /// Where the user changes what their own card says.
    static func profileSettings(on server: URL) -> URL? {
        let base = server.absoluteString
        return URL(string: base + (base.hasSuffix("/") ? "" : "/") + "index.php/settings/user")
    }
}
