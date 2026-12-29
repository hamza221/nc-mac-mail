// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import NextcloudUI
import SwiftUI

/// People to put into a group: everybody whose card can be changed and who is not in it yet, with
/// a search as in the contact list.
struct ContactPeoplePicker: View {
    let model: ContactsLoginModel
    /// Whose members are left out.
    let group: String?
    @Binding var chosen: Set<Int64>

    @Environment(ContactsBrowser.self) private var browser
    @Environment(\.ncTheme) private var theme
    @AppStorage(ContactsSortOrder.storageKey) private var orderKey = ContactsSortOrder.default.rawValue
    @State private var text = ""
    @State private var people: People?

    private static let listHeight: CGFloat = 260

    private struct People {
        var rows: [ContactEntry]
        var readOnly: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            TextField("Search contacts", text: $text, prompt: Text("Search contacts"))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(Text("Search contacts"))
            List(people?.rows ?? []) { row($0) }
                .listStyle(.bordered)
                .frame(height: Self.listHeight)
                .overlay {
                    if let people, people.rows.isEmpty {
                        Text(text.isEmpty ? "There is nobody to add." : "No matches").foregroundStyle(.secondary)
                    }
                }
            if let people, people.readOnly > 0 {
                Text(ContactGroupWording.notListed(people.readOnly))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: "\(model.revision)|\(orderKey)|\(text)") { await load() }
    }

    private func row(_ entry: ContactEntry) -> some View {
        let name = entry.displayName(order: order)
        return Toggle(
            isOn: Binding(
                get: { chosen.contains(entry.id) },
                set: { if $0 { chosen.insert(entry.id) } else { chosen.remove(entry.id) } })
        ) {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: name.isEmpty ? String(localized: "No name") : name).lineLimit(1)
                if let line = entry.secondLine(order: order) {
                    Text(verbatim: line).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .toggleStyle(.checkbox)
    }

    private var order: ContactsSortOrder { ContactsSortOrder(rawValue: orderKey) ?? .default }

    private func load() async {
        let matches = await browser.matches(text, sessionId: model.sessionId)
        guard !Task.isCancelled else { return }
        let found = await Self.people(
            model.entries, books: model.books, group: group, matching: matches, order: order)
        guard !Task.isCancelled else { return }
        people = found
    }

    /// Off the main actor: sorting some thousand names takes longer than a keystroke should.
    @concurrent
    private nonisolated static func people(
        _ entries: [ContactEntry], books: [AddressBookRecord], group: String?, matching: Set<Int64>?,
        order: ContactsSortOrder
    ) async -> People {
        let others = entries.filter { entry in
            !entry.record.isGroup && !(group.map(entry.categories.contains) ?? false)
        }
        let split = ContactsByRight(others, books: books)
        let rows = split.writable.filter { matching?.contains($0.id) ?? true }
        return People(rows: ContactsListing.sorted(rows, order: order), readOnly: split.readOnly.count)
    }
}
