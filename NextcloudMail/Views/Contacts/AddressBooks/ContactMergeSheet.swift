// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI

/// Merges two contacts: which one to keep and where, a choice for each thing they disagree on, a tick for
/// each line, and the groups. Everything else of both cards is kept without a question
/// ([ux-spec.md](../../../../docs/product/ux-spec.md#address-books-import-merge-ws-36)).
struct ContactMergeSheet: View {
    let sessionId: String

    @Environment(ContactsBrowser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    @State private var first: ContactRecord
    @State private var second: ContactRecord
    @State private var keepsFirst: Bool
    @State private var plan: ContactMergePlan?
    /// Nil: the kept contact's own.
    @State private var bookId: Int64?
    @State private var status: String?
    @State private var isMerging = false
    /// The two cards by name and a detail that tells them apart: the one not kept is deleted.
    @State private var labels = (first: "", second: "")

    private static let size = CGSize(width: 580, height: 620)
    private static let pictureHeight: CGFloat = 44

    init(sessionId: String, first: ContactRecord, second: ContactRecord) {
        self.sessionId = sessionId
        _first = State(initialValue: first)
        _second = State(initialValue: second)
        // The fuller card is the better default to keep: fewer choices to make.
        let count = { (record: ContactRecord) in (try? VCardParser.parse(record.vcard).first?.properties.count) ?? 0 }
        _keepsFirst = State(initialValue: count(first) >= count(second))
    }

    private var kept: ContactRecord { keepsFirst ? first : second }
    private var other: ContactRecord { keepsFirst ? second : first }

    var body: some View {
        let otherName = keepsFirst ? labels.second : labels.first
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text("Merge contacts").font(.headline).accessibilityAddTraits(.isHeader)
            if let plan {
                form(plan, otherName: otherName)
            } else {
                Text("These contacts cannot be read.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text("\(otherName) is deleted once your server has the merged contact.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let status { CalendarFailureLine(text: status) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Merge") { merge() }.keyboardShortcut(.defaultAction).disabled(plan == nil || isMerging)
            }
        }
        .padding(theme.metrics.spacing.comfortable)
        .frame(width: Self.size.width, height: Self.size.height)
        .onAppear(perform: rebuild)
        .onChange(of: keepsFirst) { rebuild() }
    }

    @ViewBuilder
    private func form(_ plan: ContactMergePlan, otherName: String) -> some View {
        Form {
            Section {
                Picker("Keep", selection: $keepsFirst) {
                    Text(verbatim: labels.first).tag(true)
                    Text(verbatim: labels.second).tag(false)
                }
                // Radio buttons rather than segments, which cut long labels short.
                .pickerStyle(.radioGroup)
                Picker("Address book", selection: Binding(get: { bookId ?? kept.addressBookId }, set: { bookId = $0 }))
                {
                    ForEach(VCardImportPlan.targets(browser.login(sessionId).books), id: \.id) { book in
                        Text(verbatim: book.displayName ?? String(localized: "Address book")).tag(book.id ?? 0)
                    }
                }
            }
            if !plan.singles.isEmpty {
                Section("Choose one") {
                    ForEach(Array(plan.singles.enumerated()), id: \.element.id) { index, choice in
                        Picker(selection: binding(single: index)) {
                            side(choice, .kept).tag(ContactMergePlan.Pick.kept)
                            side(choice, .other).tag(ContactMergePlan.Pick.other)
                            if choice.canCombine { Text("Both").tag(ContactMergePlan.Pick.both) }
                        } label: {
                            Text(verbatim: Self.title(choice.name))
                        }
                        .pickerStyle(.radioGroup)
                    }
                }
            }
            if !plan.multis.isEmpty {
                Section("Keep these") {
                    ForEach(Array(plan.multis.enumerated()), id: \.element.id) { index, line in
                        Toggle(isOn: binding(multi: index)) { self.line(line, otherName: otherName) }
                            .toggleStyle(.checkbox)
                    }
                }
            }
            if !plan.other.categories.isEmpty {
                Section("Groups") {
                    Toggle("Combine groups", isOn: binding(\.combinesGroups)).toggleStyle(.checkbox)
                    Text(
                        verbatim: plan.resultingGroups.isEmpty
                            ? String(localized: "None") : plan.resultingGroups.joined(separator: ", ")
                    )
                    .foregroundStyle(.secondary)
                }
            }
            if let note = Self.note(plan.extras.count, otherName: otherName) {
                Section { Text(verbatim: note).font(.callout).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        // Another card kept is another form: its choices start over.
        .id(keepsFirst)
    }

    static func note(_ extras: Int, otherName: String) -> String? {
        switch extras {
        case 0: nil
        case 1: String(localized: "1 more property of \(otherName) is kept as it is.")
        default: String(localized: "\(extras) more properties of \(otherName) are kept as they are.")
        }
    }

    private func line(_ line: ContactMergePlan.MultiValue, otherName: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: ContactFact.text(line.row, locale: locale)).fixedSize(horizontal: false, vertical: true)
            Text(
                verbatim: [
                    ContactField(line.row.field).title, ContactRowType.name(of: line.row),
                    line.side == .other ? String(localized: "from \(otherName)") : nil,
                ].compactMap(\.self).joined(separator: " · ")
            )
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func side(_ choice: ContactMergePlan.SingleChoice, _ side: ContactMergePlan.Side) -> some View {
        let lines = side == .kept ? choice.kept : choice.other
        if lines.isEmpty {
            Text("None")
        } else if choice.name == "PHOTO", let card = side == .kept ? plan?.kept : plan?.other,
            let image = card.photo?.data.flatMap(NSImage.init(data:))
        {
            Image(nsImage: image).resizable().scaledToFit().frame(height: Self.pictureHeight)
                .accessibilityLabel(
                    Text(
                        verbatim: side == .kept
                            ? String(localized: "Picture of the kept contact")
                            : String(localized: "Picture of the other contact")))
        } else {
            Text(verbatim: text(choice.name, side == .kept ? plan?.kept : plan?.other, lines)).lineLimit(4)
        }
    }

    /// A value as the card shows it.
    private func text(_ name: String, _ card: VCard?, _ lines: [DirectoryProperty]) -> String {
        if let field = ContactField(rawValue: name), let card,
            let fact = ContactFact.all(card, locale: locale).first(where: { $0.title == field.title })
        {
            return fact.value
        }
        switch name {
        case "PHOTO": return String(localized: "Picture")
        case "N":
            let parts = lines[0].decodedComponents(separator: ";")
            return [3, 1, 2, 0, 4].compactMap { $0 < parts.count ? parts[$0] : nil }.filter { !$0.isEmpty }
                .joined(separator: " ")
        case "ORG":
            return lines.map {
                $0.decodedComponents(separator: ";").filter { !$0.isEmpty }.joined(separator: " · ")
            }.joined(separator: ", ")
        default: return lines.map { $0.decodedValue() }.joined(separator: ", ")
        }
    }

    static func title(_ name: String) -> String {
        switch name {
        case "FN": String(localized: "Display name")
        case "ORG": String(localized: "Organization")
        case "TITLE": String(localized: "Title")
        case "ROLE": String(localized: "Role")
        case "PHOTO": String(localized: "Picture")
        default: ContactField(rawValue: name)?.title ?? name
        }
    }

    // MARK: - Choices

    private func binding(single index: Int) -> Binding<ContactMergePlan.Pick> {
        Binding(get: { plan?.singles[index].pick ?? .kept }, set: { plan?.singles[index].pick = $0 })
    }

    private func binding(multi index: Int) -> Binding<Bool> {
        Binding(get: { plan?.multis[index].include ?? false }, set: { plan?.multis[index].include = $0 })
    }

    private func binding(_ path: WritableKeyPath<ContactMergePlan, Bool>) -> Binding<Bool> {
        Binding(get: { plan?[keyPath: path] ?? false }, set: { plan?[keyPath: path] = $0 })
    }

    private func rebuild() {
        let login = browser.login(sessionId)
        let found = Disambiguation.labels(
            [first, second].map { .contact($0, bookName: login.book(id: $0.addressBookId)?.displayName) })
        labels = (found[0].text, found[1].text)
        guard let keptCard = try? VCardParser.parse(kept.vcard).first,
            let otherCard = try? VCardParser.parse(other.vcard).first
        else { return plan = nil }
        plan = ContactMergePlan(kept: keptCard, other: otherCard)
    }

    private func merge() {
        guard let plan else { return }
        guard let actions = browser.actions(sessionId: sessionId) else {
            status = AddressBookActions.message(for: AddressBookActions.Failure.noQueue)
            return
        }
        let (kept, other, book) = (kept, other, bookId)
        isMerging = true
        Task {
            defer { isMerging = false }
            do {
                let stayed = try await AddressBookActions(actions).merge(plan, kept: kept, other: other, into: book)
                if let id = kept.id { browser.reveal(id) }
                if stayed != nil {
                    browser.failure = String(
                        localized:
                            "The contacts were merged, but the result could not be moved to the other address book.")
                }
                dismiss()
            } catch ContactWriteError.changed {
                await reload()
                status = AddressBookActions.message(for: ContactWriteError.changed)
            } catch {
                status = AddressBookActions.message(for: error)
            }
        }
    }

    /// The cards as they are now, with the choices to make again.
    private func reload() async {
        guard let id = first.id, let one = try? await browser.store.contact(id: id),
            let id = second.id, let two = try? await browser.store.contact(id: id)
        else { return }
        (first, second) = (one, two)
        rebuild()
    }
}
