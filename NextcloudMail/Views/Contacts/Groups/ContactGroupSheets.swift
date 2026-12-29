// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// People for a group: a new one, which needs a name first, or one that exists.
struct ContactGroupPeopleSheet: View {
    let model: ContactsLoginModel
    /// Nil makes a new group.
    let group: String?

    @Environment(ContactsBrowser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme
    @State private var typed = ""
    @State private var chosen: Set<Int64> = []

    private var name: String { group ?? ContactGroupChange.cleaned(typed) }
    private var canAdd: Bool { !name.isEmpty && !chosen.isEmpty && !browser.groupWork.isBusy }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            if let group {
                Text("Add contacts to “\(group)”").font(.headline).lineLimit(2)
            } else {
                Text("New group").font(.headline)
                TextField("Name", text: $typed, prompt: Text("Name"))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(Text("Name of the group"))
                if model.groups.contains(where: { $0.name == name }) {
                    Text("There is a group with this name already. The people you choose are added to it.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ContactPeoplePicker(model: model, group: group, chosen: $chosen)
            if group == nil {
                Text("A group exists only through the people in it. Choose at least one.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("\(chosen.count) selected").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(group == nil ? "Create group" : "Add", action: add)
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canAdd)
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: 420)
    }

    private func add() {
        guard canAdd else { return }
        let (names, ids) = ([name], chosen.sorted())
        dismiss()
        Task { await browser.addToGroups(names, contactIds: ids, sessionId: model.sessionId) }
    }
}

/// A new name for a group. A name that exists joins the two, which the sheet says and the button
/// repeats.
struct ContactGroupRenameSheet: View {
    let model: ContactsLoginModel
    let group: ContactGroupSummary

    @Environment(AppSession.self) private var session
    @Environment(ContactsBrowser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme
    @State private var typed: String

    init(model: ContactsLoginModel, group: ContactGroupSummary) {
        self.model = model
        self.group = group
        _typed = State(initialValue: group.name)
    }

    private var name: String { ContactGroupChange.cleaned(typed) }
    private var other: ContactGroupSummary? { model.groups.first { $0.name == name && $0.name != group.name } }
    private var canRename: Bool { !name.isEmpty && name != group.name && !browser.groupWork.isBusy }

    var body: some View {
        let readOnly = ContactsByRight(model.members(of: group.name), books: model.books).readOnly.count
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text("Rename “\(group.name)”").font(.headline).lineLimit(2)
            TextField("Name", text: $typed, prompt: Text("Name"))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(Text("Name of the group"))
                .onSubmit(rename)
            if let other {
                Text(
                    "There is already a group “\(other.name)” with \(other.count) in it. The two become one, and cannot be taken apart again."
                )
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            }
            if readOnly > 0 {
                Text(ContactGroupWording.renaming(readOnly: readOnly))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(other == nil ? "Rename" : "Join groups", action: rename)
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canRename)
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: 400)
    }

    private func rename() {
        guard canRename else { return }
        let new = name
        dismiss()
        Task {
            await browser.renameGroup(
                group.name, to: new, sessionId: model.sessionId, navigation: session.navigation)
        }
    }
}

/// The selected contacts into one or several groups, or a new one.
struct ContactAddToGroupsSheet: View {
    let model: ContactsLoginModel
    let contacts: ContactsByRight

    @Environment(ContactsBrowser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme
    @State private var chosen: Set<String> = []
    @State private var typed = ""

    private static let listHeight: CGFloat = 200

    private var names: [String] {
        let new = ContactGroupChange.cleaned(typed)
        return model.groups.map(\.name).filter(chosen.contains) + (new.isEmpty || chosen.contains(new) ? [] : [new])
    }

    private var canAdd: Bool { !names.isEmpty && !browser.groupWork.isBusy }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text(ContactGroupWording.adding(contacts.writable.count)).font(.headline)
            if !model.groups.isEmpty {
                List(model.groups) { group in
                    let isIn = contacts.writable.allSatisfy { $0.categories.contains(group.name) }
                    Toggle(isOn: isIn ? .constant(true) : binding(group.name)) {
                        Text(verbatim: group.name).lineLimit(1)
                    }
                    .toggleStyle(.checkbox)
                    .disabled(isIn)
                    .help(isIn ? Text("All of them are in this group.") : Text(verbatim: group.name))
                }
                .listStyle(.bordered)
                .frame(height: Self.listHeight)
            }
            TextField("New group", text: $typed, prompt: Text("New group"))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(Text("New group"))
                .onSubmit(add)
            if !contacts.readOnly.isEmpty {
                Text(ContactGroupWording.leavingOut(contacts.readOnly.count))
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add", action: add)
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canAdd)
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: 380)
    }

    private func binding(_ name: String) -> Binding<Bool> {
        Binding(
            get: { chosen.contains(name) },
            set: { if $0 { chosen.insert(name) } else { chosen.remove(name) } })
    }

    private func add() {
        guard canAdd else { return }
        let (names, ids) = (names, contacts.writable.map(\.id))
        dismiss()
        Task { await browser.addToGroups(names, contactIds: ids, sessionId: model.sessionId) }
    }
}
