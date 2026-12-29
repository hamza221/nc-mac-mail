// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NextcloudUI
import SwiftUI

/// One thing a card says, as a line to read: what it is, which one of them, and the value.
nonisolated struct ContactFact: Equatable, Identifiable, Sendable {
    let id: Int
    let title: String
    /// The type or label: "Work mobile".
    let type: String?
    let value: String
    /// Where the value leads, for those that may be opened.
    let link: URL?

    /// The whole line for somebody who hears it.
    var spoken: String { [title, type, value].compactMap(\.self).joined(separator: ", ") }

    /// Everything but the name on top, the groups and the notes, in the order of web Contacts.
    static func all(_ card: VCard, locale: Locale = .current) -> [ContactFact] {
        var facts: [ContactFact] = []
        func add(_ title: String, _ value: String?, type: String? = nil, link: URL? = nil) {
            guard let value, !value.isEmpty else { return }
            facts.append(ContactFact(id: facts.count, title: title, type: type, value: value, link: link))
        }
        add(String(localized: "Title"), card.title)
        add(String(localized: "Organization"), card.organization.joined(separator: " · "))
        for field in ContactField.allCases where field != .note {
            if let kind = field.rows {
                for row in card.rows(kind) where !row.isEmpty {
                    add(field.title, text(row, locale: locale), type: ContactRowType.name(of: row), link: link(row))
                }
                continue
            }
            switch field {
            case .birthday: add(field.title, card.birthday.map { text($0, locale: locale) })
            case .anniversary: add(field.title, card.anniversary.map { text($0, locale: locale) })
            case .deathDate: add(field.title, card.deathDate.map { text($0, locale: locale) })
            case .gender: add(field.title, card.gender.map(text))
            case .manager: add(field.title, card.manager?.name)
            case .nickname: add(field.title, card.nicknames.joined(separator: ", "))
            case .relationship:
                add(
                    field.title,
                    card.relationship.map { id in
                        ContactChoice.relationships.first { $0.id == id.uppercased() }?.title ?? id
                    })
            case .detailedName:
                let parts = card.name.map { [$0.prefixes, $0.given, $0.additional, $0.family, $0.suffixes] } ?? []
                let name = parts.filter { !$0.isEmpty }.joined(separator: " ")
                // Most cards have the same name twice.
                if name != card.formattedName { add(field.title, name) }
            default: add(field.title, card.property(field.rawValue)?.decodedValue())
            }
        }
        return facts
    }

    static func text(_ row: VCardRow, locale: Locale = .current) -> String {
        switch row.field {
        case .address:
            let part = { (index: Int) in index < row.components.count ? row.components[index] : "" }
            return [
                part(0), part(1), part(2),
                [part(5), part(3)].filter { !$0.isEmpty }.joined(separator: " "), part(4), part(6),
            ].filter { !$0.isEmpty }.joined(separator: "\n")
        case .location: return coordinates(row) ?? row.value
        case .language: return language(row.value, locale: locale)
        // The server gives a 4.0 number out as a URI.
        case .phone: return row.value.lowercased().hasPrefix("tel:") ? String(row.value.dropFirst(4)) : row.value
        default: return row.value
        }
    }

    /// `52.52, 13.405`, the way maps write it, from either spelling a card has.
    static func coordinates(_ row: VCardRow) -> String? {
        row.geo.map { $0.text(asURI: false).replacingOccurrences(of: ";", with: ", ") }
    }

    static func language(_ tag: String, locale: Locale = .current) -> String {
        locale.localizedString(forIdentifier: tag)?.localizedCapitalized ?? tag
    }

    static func text(_ gender: VCardGender) -> String {
        let name = ContactChoice.genders.first { $0.id == gender.code }?.title ?? gender.code
        return [name, gender.identity].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// A date as the user writes it; without a year where the card has none.
    static func text(_ day: VCardDate, locale: Locale = .current) -> String {
        guard let date = ContactDay.date(day) else { return day.raw }
        var style = Date.FormatStyle(locale: locale, calendar: ContactDay.calendar(in: .gmt), timeZone: .gmt)
            .day().month(.wide)
        if day.year != nil { style = style.year() }
        return date.formatted(style)
    }

    static func link(_ row: VCardRow) -> URL? {
        switch row.field {
        case .email: ContactLinks.mailto(row.value)
        case .phone: ContactLinks.tel(row.value)
        case .url: ContactLinks.website(row.value)
        case .social: ContactLinks.web(row.value)
        default: nil
        }
    }
}

/// Everything a card says below its head: in the contact list, and read-only on a person in mail.
struct ContactDetails: View {
    let card: VCard
    /// Each title over its value, where there is no room beside it.
    var isNarrow = false

    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.loose) {
            let facts = ContactFact.all(card, locale: locale)
            if !facts.isEmpty { list(facts) }
            if !card.categories.isEmpty {
                section(String(localized: "Groups")) { ContactChipFlow(items: card.categories) { NCChip($0) } }
            }
            if let note = card.note, !note.isEmpty {
                section(ContactField.note.title) {
                    Text(verbatim: note).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            ContactOtherPropertiesView(properties: ContactOtherProperties.of(card))
        }
    }

    @ViewBuilder
    private func list(_ facts: [ContactFact]) -> some View {
        if isNarrow {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
                ForEach(facts) { fact in
                    VStack(alignment: .leading, spacing: 0) {
                        title(fact).font(.caption)
                        value(fact)
                    }
                }
            }
        } else {
            Grid(
                alignment: .leadingFirstTextBaseline, horizontalSpacing: theme.metrics.spacing.standard,
                verticalSpacing: theme.metrics.spacing.tight
            ) {
                ForEach(facts) { fact in
                    GridRow {
                        title(fact).gridColumnAlignment(.trailing).multilineTextAlignment(.trailing)
                        value(fact)
                    }
                }
            }
        }
    }

    private func title(_ fact: ContactFact) -> some View {
        Text(verbatim: [fact.title, fact.type].compactMap(\.self).joined(separator: " · "))
            .foregroundStyle(.secondary)
            // The value says it all in one go.
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func value(_ fact: ContactFact) -> some View {
        Group {
            if let link = fact.link {
                Link(destination: link) { Text(verbatim: fact.value).multilineTextAlignment(.leading) }
            } else {
                Text(verbatim: fact.value).textSelection(.enabled)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(Text(verbatim: fact.spoken))
        .contextMenu {
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(fact.value, forType: .string)
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

/// The lines neither the card nor its editor has a place for.
nonisolated enum ContactOtherProperties {
    private static let known = Set(
        [
            "VERSION", "UID", "REV", "PRODID", "FN", "ORG", "TITLE", "CATEGORIES", "PHOTO", "X-ANNIVERSARY",
            "X-NC-EXCLUDE-FROM-BIRTHDAY-CALENDAR",
        ] + ContactField.allCases.map(\.rawValue))

    static func of(_ card: VCard) -> [DirectoryProperty] {
        let labels = card.properties.filter { $0.isNamed("X-ABLABEL") }
        func isAnniversary(_ property: DirectoryProperty) -> Bool {
            property.isNamed("X-ABDATE")
                && labels.contains {
                    $0.group?.lowercased() == property.group?.lowercased()
                        && ["_$!<Anniversary>!$_", "Anniversary"].contains($0.decodedValue())
                }
        }
        let isKnown = { (property: DirectoryProperty) in
            known.contains(property.name.uppercased()) || isAnniversary(property)
        }
        // A label is shown beside its line, so only the label of an unknown line is left over.
        let groups = Set(card.properties.filter(isKnown).compactMap { $0.group?.lowercased() })
        return card.properties.filter { property in
            !isKnown(property)
                && !(property.isNamed("X-ABLABEL") && property.group.map { groups.contains($0.lowercased()) } == true)
        }
    }
}

/// "Other properties": shown as written and never edited, so another client's data passes through an edit
/// untouched.
struct ContactOtherPropertiesView: View {
    let properties: [DirectoryProperty]

    @Environment(\.ncTheme) private var theme

    var body: some View {
        if !properties.isEmpty {
            DisclosureGroup {
                Grid(
                    alignment: .leadingFirstTextBaseline, horizontalSpacing: theme.metrics.spacing.standard,
                    verticalSpacing: theme.metrics.spacing.hairline
                ) {
                    ForEach(Array(properties.enumerated()), id: \.offset) { _, property in
                        GridRow {
                            Text(verbatim: property.name).foregroundStyle(.secondary).accessibilityHidden(true)
                            Text(verbatim: property.decodedValue())
                                .lineLimit(3)
                                .textSelection(.enabled)
                                .accessibilityLabel(
                                    Text(verbatim: "\(property.name), \(property.decodedValue())"))
                        }
                    }
                }
                .font(.callout)
            } label: {
                Text("Other properties (\(properties.count))").font(.headline)
            }
            .help(String(localized: "Properties written by other apps. They are kept as they are when you edit."))
        }
    }
}

/// Chips that wrap onto as many lines as they need.
struct ContactChipFlow<Chip: View>: View {
    let items: [String]
    let chip: (String) -> Chip

    @Environment(\.ncTheme) private var theme

    var body: some View {
        ContactFlowLayout(spacing: theme.metrics.spacing.tight) {
            ForEach(items, id: \.self) { chip($0) }
        }
    }
}

/// Left-to-right wrapping layout for chips.
struct ContactFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += lineHeight + spacing
                x = 0
                lineHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: min(widest, width), height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += lineHeight + spacing
                x = bounds.minX
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
