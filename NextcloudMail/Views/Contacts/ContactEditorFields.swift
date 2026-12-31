// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NextcloudUI
import SwiftUI

/// "Add more info": the common fields, and the others one step further, as on the web.
struct ContactAddFieldMenu: View {
    let add: (ContactField) -> Void

    var body: some View {
        Menu {
            ForEach(ContactField.common) { button($0) }
            Divider()
            Menu("More Fields") { ForEach(ContactField.more) { button($0) } }
        } label: {
            Label {
                Text("Add more info")
            } icon: {
                MailSymbol.add.view(size: .small, label: .decorative)
            }
        }
        .fixedSize()
    }

    private func button(_ field: ContactField) -> some View { Button(field.title) { add(field) } }
}

struct ContactRemoveButton: View {
    let what: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            MailSymbol.remove.view(size: .small, label: .text("Remove \(what)"))
        }
        .buttonStyle(.borderless)
        .help(String(localized: "Remove \(what)"))
    }
}

/// Why Save waits, under the value it is about.
struct ContactProblemText: View {
    let problem: ContactDraft.Problem

    @Environment(\.ncTheme) private var theme

    var body: some View {
        Label {
            Text(verbatim: problem.message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            MailSymbol.warning.view(size: .small, label: .decorative)
        }
        .font(.caption)
        .foregroundStyle(theme.colors.error.element)
        .accessibilityElement(children: .combine)
    }
}

/// One line: its type or label, its value, and Remove.
struct ContactRowEditor: View {
    @Binding var row: VCardRow
    /// The line as the card has it.
    let original: VCardRow?
    let problem: ContactDraft.Problem?
    let id: UUID
    let focus: FocusState<ContactEditor.Focus?>.Binding
    let remove: () -> Void

    @Environment(\.ncTheme) private var theme

    private var title: String { ContactField(row.field).title }
    /// "Phone, Work mobile": what VoiceOver says before the value.
    private var spoken: String { [title, ContactRowType.name(of: row)].compactMap(\.self).joined(separator: ", ") }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.metrics.spacing.standard) {
            if ContactRowType.isOffered(for: row) { typeMenu }
            VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
                if row.label != nil {
                    field(
                        String(localized: "Label"), prompt: String(localized: "Label"),
                        text: Binding(get: { row.label ?? "" }, set: { row.label = $0 })
                    )
                    .accessibilityLabel(Text("Label of \(title)"))
                }
                value
                if let problem { ContactProblemText(problem: problem) }
            }
            ContactRemoveButton(what: spoken, action: remove)
        }
    }

    private var typeMenu: some View {
        Picker(
            "Type",
            selection: Binding(get: { ContactRowType(of: row) }, set: { $0.apply(to: &row) })
        ) {
            ForEach(ContactRowType.options(for: row)) { Text(verbatim: $0.title).tag($0.id) }
        }
        .labelsHidden()
        .fixedSize()
        .accessibilityLabel(Text("Type of \(title)"))
    }

    @ViewBuilder
    private var value: some View {
        switch row.field {
        case .address:
            ForEach(Array(Self.addressParts.enumerated()), id: \.offset) { offset, part in
                let text = field(
                    part.title, prompt: part.title,
                    text: Binding(
                        get: { part.index < row.components.count ? row.components[part.index] : "" },
                        set: { row.components[part.index] = $0 })
                )
                .accessibilityLabel(Text(verbatim: "\(spoken), \(part.title)"))
                if offset == 0 { text.focused(focus, equals: .row(id)) } else { text }
            }
        case .language:
            ContactLanguageMenu(tag: $row.value).focused(focus, equals: .row(id))
                .frame(maxWidth: .infinity, alignment: .leading)
        case .location:
            field(title, prompt: String(localized: "Latitude, longitude"), text: coordinates)
                .accessibilityLabel(Text(verbatim: spoken))
                .focused(focus, equals: .row(id))
        default:
            field(title, prompt: placeholder, text: $row.value)
                .accessibilityLabel(Text(verbatim: spoken))
                .focused(focus, equals: .row(id))
        }
    }

    private func field(_ title: String, prompt: String, text: Binding<String>) -> some View {
        TextField(title, text: text, prompt: Text(verbatim: prompt)).labelsHidden()
    }

    private var placeholder: String {
        switch row.field {
        case .social:
            ContactChoice.best(for: row.types, in: row.field.typeChoices)?.placeholder ?? "https://example.com/…"
        case .url: "https://example.com"
        case .email: "name@example.com"
        case .cloud: "name@cloud.example.com"
        default: title
        }
    }

    /// Shown the way maps write them. The line only changes when the text does.
    private var coordinates: Binding<String> {
        let shown = original.flatMap(ContactFact.coordinates)
        return Binding(
            get: { row.value == original?.value ? shown ?? row.value : row.value },
            set: { row.value = $0 == shown ? original?.value ?? $0 : $0 })
    }

    /// In the web's order, which is that of an envelope, with the place each has on the line.
    private static let addressParts: [(index: Int, title: String)] = [
        (2, String(localized: "Street")), (1, String(localized: "Address line 2")),
        (0, String(localized: "Post office box")), (5, String(localized: "Postal code")),
        (3, String(localized: "City")), (4, String(localized: "State or region")), (6, String(localized: "Country")),
    ]
}

// MARK: - Dates

/// A day, with or without its year.
struct ContactDateField: View {
    let title: String
    @Binding var day: VCardDate?

    /// The year to go back to when "No year" is switched off again.
    @State private var year: Int?
    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    var body: some View {
        LabeledContent(title) {
            if let day, let date = ContactDay.date(day), let month = day.month, let number = day.day {
                HStack(spacing: theme.metrics.spacing.standard) {
                    if day.year == nil {
                        yearless(day, month: month, number: number)
                    } else {
                        DatePicker(
                            title, selection: Binding(get: { date }, set: { self.day = ContactDay.vcard($0) }),
                            displayedComponents: .date
                        )
                        .labelsHidden()
                        .datePickerStyle(.compact)
                        .environment(\.timeZone, .gmt)
                        .fixedSize()
                        .accessibilityLabel(Text(verbatim: title))
                    }
                    Toggle("No year", isOn: hasNoYear(day))
                        .toggleStyle(.checkbox)
                        .fixedSize()
                        .accessibilityLabel(Text("\(title) without a year"))
                }
            } else {
                // A card can say "about 1850", which no picker shows.
                HStack(spacing: theme.metrics.spacing.standard) {
                    if let raw = day?.raw, !raw.isEmpty { Text(verbatim: raw).foregroundStyle(.secondary) }
                    Button("Choose a date") { day = ContactDay.vcard(.now, in: .current) }
                }
            }
        }
    }

    /// The system's picker always shows a year.
    private func yearless(_ day: VCardDate, month: Int, number: Int) -> some View {
        HStack(spacing: theme.metrics.spacing.tight) {
            Picker(
                "Day",
                selection: Binding(
                    get: { number }, set: { self.day = ContactDay.change(day, year: nil, number: $0) })
            ) {
                ForEach(1...ContactDay.days(in: month), id: \.self) { Text($0, format: .number).tag($0) }
            }
            .accessibilityLabel(Text("\(title), day"))
            Picker(
                "Month",
                selection: Binding(
                    get: { month }, set: { self.day = ContactDay.change(day, year: nil, month: $0) })
            ) {
                ForEach(Array(monthNames.enumerated()), id: \.offset) { Text(verbatim: $1).tag($0 + 1) }
            }
            .accessibilityLabel(Text("\(title), month"))
        }
        .labelsHidden()
        .fixedSize()
    }

    private var monthNames: [String] {
        var calendar = ContactDay.calendar(in: .gmt)
        calendar.locale = locale
        return calendar.standaloneMonthSymbols
    }

    private func hasNoYear(_ day: VCardDate) -> Binding<Bool> {
        Binding(
            get: { day.year == nil },
            set: { hasNoYear in
                if hasNoYear { year = day.year }
                let current = ContactDay.vcard(.now, in: .current)?.year
                self.day = ContactDay.change(day, year: hasNoYear ? nil : year ?? current)
            })
    }
}

// MARK: - Menus

struct ContactGenderField: View {
    @Binding var gender: VCardGender?

    var body: some View {
        // The words beside the code (`F;Lady`) are not in the web's editor either, and stay.
        ContactChoicePicker(
            title: ContactField.gender.title, choices: ContactChoice.genders,
            selection: Binding(
                get: { gender?.code ?? "" },
                set: { code in
                    let new = VCardGender(code: code, identity: gender?.identity ?? "")
                    gender = new.isEmpty ? nil : new
                }))
    }
}

struct ContactRelationshipField: View {
    @Binding var relationship: String

    var body: some View {
        ContactChoicePicker(
            title: ContactField.relationship.title, choices: ContactChoice.relationships, selection: $relationship)
    }
}

/// A menu of choices, with what the card says when it is none of them.
private struct ContactChoicePicker: View {
    let title: String
    let choices: [ContactChoice]
    @Binding var selection: String

    var body: some View {
        Picker(title, selection: known) {
            Text("Not set").tag("")
            if !selection.isEmpty, !choices.contains(where: { $0.id == known.wrappedValue }) {
                Text(verbatim: selection).tag(selection)
            }
            ForEach(choices) { Text(verbatim: $0.title).tag($0.id) }
        }
    }

    /// Some write `friend`. That is the same choice, and stays as it is until another one is made.
    private var known: Binding<String> {
        Binding(
            get: { choices.first { $0.id == selection.uppercased() }?.id ?? selection },
            set: { if $0 != selection.uppercased() { selection = $0 } })
    }
}

struct ContactTimeZoneField: View {
    @Binding var zone: String

    var body: some View {
        LabeledContent(ContactField.timeZone.title) {
            Menu {
                let here = TimeZone.current.identifier
                Button(here) { zone = here }
                Divider()
                TimeZoneRegionMenus { zone = $0 }
            } label: {
                Text(verbatim: zone.isEmpty ? String(localized: "Choose a time zone") : zone)
            }
            .fixedSize()
            .accessibilityLabel(Text(ContactField.timeZone.title))
            .accessibilityValue(Text(verbatim: zone))
        }
    }
}

/// The languages of this Mac, the user's own first and the others by letter. A server has a list of its own,
/// but only shows it to its web page.
struct ContactLanguageMenu: View {
    @Binding var tag: String

    @Environment(\.locale) private var locale

    var body: some View {
        Menu {
            ForEach(Self.preferred, id: \.self) { choice($0) }
            Divider()
            ForEach(Self.letters(locale), id: \.letter) { group in
                Menu(group.letter) { ForEach(group.tags, id: \.self) { choice($0) } }
            }
        } label: {
            Text(verbatim: tag.isEmpty ? String(localized: "Choose a language") : name(tag))
        }
        .fixedSize()
        .accessibilityLabel(Text(ContactField.language.title))
        .accessibilityValue(Text(verbatim: tag.isEmpty ? "" : name(tag)))
    }

    private func choice(_ code: String) -> some View { Button(name(code)) { tag = code } }

    private func name(_ tag: String) -> String { ContactFact.language(tag, locale: locale) }

    private static let preferred = Locale.preferredLanguages.reduce(into: [String]()) { codes, tag in
        if let code = Locale(identifier: tag).language.languageCode?.identifier, !codes.contains(code) {
            codes.append(code)
        }
    }

    private static let codes = Array(
        Set(Locale.availableIdentifiers.compactMap { Locale(identifier: $0).language.languageCode?.identifier }))

    private static func letters(_ locale: Locale) -> [(letter: String, tags: [String])] {
        let named = codes.map { (code: $0, name: ContactFact.language($0, locale: locale)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let groups = Dictionary(grouping: named) {
            String($0.name.prefix(1)).folding(options: .diacriticInsensitive, locale: locale).uppercased()
        }
        return groups.map { ($0.key, $0.value.map(\.code)) }
            .sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    }
}

// MARK: - Line manager

/// Somebody to choose, by what a card keeps of them.
nonisolated struct ContactPerson: Identifiable, Hashable, Sendable {
    let uid: String
    let name: String

    var id: String { uid }

    /// The people of one address book, but for the contact itself. The name a manager is stored under is the
    /// one in `FN`, whatever the list is sorted by.
    @MainActor
    static func all(in book: Int64?, of login: ContactsLoginModel, but own: String?) -> [ContactPerson] {
        var seen: Set<String> = []
        return login.entries.compactMap { entry -> ContactPerson? in
            guard entry.record.addressBookId == book, !entry.record.isGroup, let uid = entry.record.uid, uid != own,
                seen.insert(uid).inserted
            else { return nil }
            let name = entry.displayName(order: .displayName)
            return name.isEmpty ? nil : ContactPerson(uid: uid, name: name)
        }
    }

    static func matching(_ text: String, in people: [ContactPerson]) -> [ContactPerson] {
        let words = text.split(whereSeparator: \.isWhitespace)
        return people.filter { person in words.allSatisfy { person.name.localizedStandardContains($0) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct ContactManagerField: View {
    @Binding var manager: VCardManager?
    let people: [ContactPerson]

    @State private var isChoosing = false

    var body: some View {
        LabeledContent(ContactField.manager.title) {
            Button(manager?.name ?? String(localized: "Choose a contact")) { isChoosing = true }
                .accessibilityLabel(Text(ContactField.manager.title))
                .accessibilityValue(Text(verbatim: manager?.name ?? ""))
                .popover(isPresented: $isChoosing, arrowEdge: .bottom) {
                    ContactPersonChooser(people: people) { person in
                        manager = VCardManager(name: person.name, uid: person.uid)
                        isChoosing = false
                    }
                }
        }
    }
}

/// A search over contacts. Return takes the first one.
struct ContactPersonChooser: View {
    let people: [ContactPerson]
    let choose: (ContactPerson) -> Void

    @State private var search = ""
    @FocusState private var isSearching: Bool
    @Environment(\.ncTheme) private var theme

    var body: some View {
        let matches = ContactPerson.matching(search, in: people)
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            TextField("Search contacts", text: $search)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(Text("Search contacts"))
                .focused($isSearching)
                .onSubmit { if let first = matches.first { choose(first) } }
                .submitScope()
            if matches.isEmpty {
                Text(
                    people.isEmpty
                        ? "There is no other contact in this address book." : "No matching contacts."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
                        ForEach(matches) { person in
                            Button {
                                choose(person)
                            } label: {
                                NCUserBubble(displayName: person.name)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: Self.listHeight)
            }
        }
        .padding(theme.metrics.spacing.standard)
        .frame(width: Self.width)
        .onAppear { isSearching = true }
    }

    /// Popover chrome rather than spacing tokens, like the contact card's.
    private static let width = 280.0
    private static let listHeight = 220.0
}
