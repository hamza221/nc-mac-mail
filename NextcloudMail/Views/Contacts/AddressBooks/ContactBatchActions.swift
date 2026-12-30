// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import NextcloudUI
import SwiftUI
import UniformTypeIdentifiers

/// The multi-selection pane's actions: Merge… (exactly two people), Add to groups…, Export… and
/// Delete, which goes through the list's own confirmation (`ContactsBrowser.requestDelete`). Add to
/// groups and Delete work on the contacts that allow it, and the pane says how many do not.
struct ContactBatchActions: View {
    let sessionId: String

    @Environment(ContactsBrowser.self) private var browser
    @Environment(\.ncTheme) private var theme
    @State private var merging: MergePair?
    @State private var export: VCardFile?
    @State private var isGrouping = false

    var body: some View {
        let records = browser.selectedContacts(sessionId: sessionId)
        let model = browser.login(sessionId)
        let split = ContactsByRight(model.entries.filter { browser.selection.contains($0.id) }, books: model.books)
        let readOnly = !split.readOnly.isEmpty
        let people = records.filter { !$0.isGroup }
        VStack(spacing: theme.metrics.spacing.standard) {
            HStack(spacing: theme.metrics.spacing.standard) {
                Button("Merge…") {
                    if people.count == 2 { merging = MergePair(first: people[0], second: people[1]) }
                }
                .disabled(people.count != 2 || records.count != 2 || readOnly)
                .help(
                    people.count == 2
                        ? (readOnly
                            ? String(localized: "One of these contacts is in a read-only address book.")
                            : String(localized: "Merge these two contacts into one"))
                        : String(localized: "Select exactly two contacts to merge them."))
                Button("Add to groups…") { isGrouping = true }
                    .disabled(split.writable.isEmpty || browser.groupWork.isBusy)
                Menu("Move or copy") { ContactMovingMenu(contacts: records, sessionId: sessionId) }.fixedSize()
                Button("Export…") {
                    export = VCardFile(data: VCardExport.data(records), name: VCardExport.fileName(nil))
                }
                Button("Delete", role: .destructive) {
                    browser.requestDelete(split.removable.map(\.record), leftOut: records.count - split.removable.count)
                }
                .disabled(split.removable.isEmpty)
                .help(String(localized: "Delete \(split.removable.count) contacts"))
            }
            if readOnly {
                Text(
                    split.writable.isEmpty
                        ? String(localized: "All of them are in a read-only address book.")
                        : ContactGroupWording.batch(
                            readOnly: split.readOnly.count, canDeleteAll: split.removable.count == records.count)
                )
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
        }
        .sheet(isPresented: $isGrouping) { ContactAddToGroupsSheet(model: model, contacts: split) }
        .sheet(item: $merging) { pair in
            ContactMergeSheet(sessionId: sessionId, first: pair.first, second: pair.second)
        }
        .fileExporter(
            isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }),
            document: export, contentType: .vCard, defaultFilename: export?.name
        ) { _ in }
    }
}

private struct MergePair: Identifiable {
    let first: ContactRecord
    let second: ContactRecord
    var id: String { "\(first.href)|\(second.href)" }
}
