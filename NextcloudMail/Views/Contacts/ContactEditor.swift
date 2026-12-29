// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailStore
import NextcloudUI
import SwiftUI

/// Edit mode: the fields the contact has, and **Add more info** for the others
/// ([ux-spec.md](../../../docs/product/ux-spec.md#the-contact-card-and-its-editor-ws-63)). Saving hands the
/// draft back; the caller queues it.
struct ContactEditor: View {
    /// Where the keyboard goes when a field is added.
    enum Focus: Hashable {
        case name
        case field(ContactField)
        case row(UUID)
    }

    @Binding var draft: ContactDraft
    /// Every group of the login, for the "Existing group" menu.
    let groups: [String]
    /// The other contacts of the same address book, one of whom can be the line manager.
    let people: [ContactPerson]
    let title: String
    var bookPicker: AnyView?
    let onCancel: () -> Void
    let onSave: (ContactDraft) -> Void

    @Environment(\.ncTheme) private var theme
    @FocusState private var focus: Focus?
    /// Gets the keyboard as soon as it is on screen: the name first, then each field that is added.
    @State private var arriving: Focus? = .name
    @State private var newGroup = ""
    @State private var isSaved = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                Form {
                    if let bookPicker { Section { bookPicker } }
                    nameSection
                    detailedNameSection
                    ForEach(Self.lineFields.filter { !draft.rows($0).isEmpty }, id: \.self) { rowsSection($0) }
                    singlesSection([.birthday, .birthplace, .anniversary, .deathDate, .deathplace])
                    singlesSection([.manager, .relationship, .gender, .timeZone])
                    if draft.shown.contains(.note) { noteSection }
                    groupsSection
                    Section {
                        ContactAddFieldMenu { add($0, scroll) }
                        ContactOtherPropertiesView(properties: ContactOtherProperties.of(draft.base))
                    }
                }
                .formStyle(.grouped)
                // A text field in a form keeps Return to itself, so the button never hears of it.
                .onSubmit(save)
            }
            Divider()
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.primary)
                    .disabled(!canSave)
                    .help(saveHelp)
            }
            .padding(theme.metrics.spacing.standard)
        }
    }

    private var canSave: Bool { draft.hasChanges && draft.problems.isEmpty }

    /// Once: the editor closes when the write is queued, and Return can come again before that.
    private func save() {
        guard canSave, !isSaved else { return }
        isSaved = true
        onSave(draft)
    }

    /// The fields a contact can have several of, in the web's order.
    private static let lineFields = ContactField.allCases.compactMap(\.rows)

    private var saveHelp: String {
        if let problem = draft.problems.first { return problem.message }
        return draft.isNew && !draft.hasChanges ? ContactDraft.Problem.noName.message : ""
    }

    /// Shows the field and goes to it. One that a contact has once and is there already is only gone to.
    private func add(_ field: ContactField, _ scroll: ScrollViewProxy) {
        let target: Focus = draft.add(field).map { .row($0.id) } ?? .field(field)
        arriving = target
        // It can be scrolled to once the form was laid out again.
        Task { withAnimation { scroll.scrollTo(target, anchor: .center) } }
    }

    private func arrival(_ target: Focus) -> some ViewModifier {
        FocusOnArrival(isArriving: arriving == target) {
            if canFocus(target) { focus = target }
            arriving = nil
        }
    }

    /// A menu takes the keyboard only when the user has switched that on for all controls. Asked in vain,
    /// SwiftUI would give it to the first field, far from the new one.
    private func canFocus(_ target: Focus) -> Bool {
        let field: ContactField? =
            switch target {
            case .name: nil
            case .field(let field): field
            case .row(let id): draft.rows.first { $0.id == id }.map { ContactField($0.row.field) }
            }
        switch field {
        case .gender, .relationship, .timeZone, .manager, .language: return NSApp.isFullKeyboardAccessEnabled
        default: return true
        }
    }

    /// A field cannot take the keyboard before it is there, and only the field knows when that is. SwiftUI also
    /// forgets a focus that is set while it still handles the press that brought the field, hence the wait.
    private struct FocusOnArrival: ViewModifier {
        let isArriving: Bool
        let focus: () -> Void

        func body(content: Content) -> some View {
            content.task(id: isArriving) {
                guard isArriving else { return }
                try? await Task.sleep(for: .milliseconds(20))
                if !Task.isCancelled { focus() }
            }
        }
    }

    // MARK: - Name and work

    private var nameSection: some View {
        Section {
            TextField("Name", text: $draft.formattedName, prompt: Text(verbatim: draft.effectiveFormattedName))
                .focused($focus, equals: .name)
                .modifier(arrival(.name))
            if draft.problems.contains(.noName) { ContactProblemText(problem: .noName) }
            TextField("Title", text: $draft.title)
            TextField("Organization", text: $draft.organization)
            // Asked for once there is something it is a part of.
            if !draft.organization.isEmpty || !draft.department.isEmpty {
                TextField("Department", text: $draft.department)
            }
        }
    }

    @ViewBuilder
    private var detailedNameSection: some View {
        let singles = [ContactField.nickname, .phoneticFirstName, .phoneticLastName].filter(draft.shown.contains)
        if draft.shown.contains(.detailedName) || !singles.isEmpty {
            Section {
                if draft.shown.contains(.detailedName) {
                    TextField("Prefix", text: $draft.prefix)
                        .focused($focus, equals: .field(.detailedName))
                        .modifier(arrival(.field(.detailedName)))
                        .id(Focus.field(.detailedName))
                    TextField("First name", text: $draft.given)
                    TextField("Additional names", text: $draft.additional)
                    TextField("Last name", text: $draft.family)
                    TextField("Suffix", text: $draft.suffix)
                }
                ForEach(singles) { single($0) }
            } header: {
                HStack {
                    Text(ContactField.detailedName.title)
                    Spacer()
                    if draft.shown.contains(.detailedName) {
                        if !draft.composedName.isEmpty, draft.composedName != draft.formattedName {
                            Button("Use as Name") { draft.formattedName = draft.composedName }
                                .controlSize(.small)
                                .help(String(localized: "Shows this contact as “\(draft.composedName)”"))
                        }
                        ContactRemoveButton(what: ContactField.detailedName.title) { draft.remove(.detailedName) }
                    }
                }
            }
        }
    }

    // MARK: - Lines

    private func rowsSection(_ field: VCardField) -> some View {
        let title = ContactField(field).title
        return Section(title) {
            ForEach($draft.rows) { $row in
                if row.row.field == field {
                    ContactRowEditor(
                        row: $row.row, original: draft.original(of: row.row), problem: draft.problem(row),
                        id: row.id, focus: $focus
                    ) { draft.rows.removeAll { $0.id == row.id } }
                    .modifier(arrival(.row(row.id)))
                    .id(Focus.row(row.id))
                }
            }
        }
    }

    @ViewBuilder
    private func singlesSection(_ fields: [ContactField]) -> some View {
        let shown = fields.filter(draft.shown.contains)
        if !shown.isEmpty { Section { ForEach(shown) { single($0) } } }
    }

    private func single(_ field: ContactField) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Group {
                switch field {
                case .birthday: ContactDateField(title: field.title, day: $draft.birthday)
                case .anniversary: ContactDateField(title: field.title, day: $draft.anniversary)
                case .deathDate: ContactDateField(title: field.title, day: $draft.deathDate)
                case .gender: ContactGenderField(gender: $draft.gender)
                case .manager: ContactManagerField(manager: $draft.manager, people: people)
                case .relationship: ContactRelationshipField(relationship: $draft[.relationship])
                case .timeZone: ContactTimeZoneField(zone: $draft[.timeZone])
                case .nickname: TextField(field.title, text: $draft.nickname)
                default: TextField(field.title, text: $draft[field])
                }
            }
            .focused($focus, equals: .field(field))
            ContactRemoveButton(what: field.title) { draft.remove(field) }
        }
        .modifier(arrival(.field(field)))
        .id(Focus.field(field))
    }

    private var noteSection: some View {
        Section(ContactField.note.title) {
            TextEditor(text: $draft[.note])
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: Self.noteHeight)
                .focused($focus, equals: .field(.note))
                .accessibilityLabel(Text(ContactField.note.title))
                .modifier(arrival(.field(.note)))
                .id(Focus.field(.note))
        }
    }

    private static let noteHeight = 80.0

    // MARK: - Groups

    private var groupsSection: some View {
        Section("Groups") {
            if !draft.categories.isEmpty {
                ContactChipFlow(items: draft.categories) { name in
                    NCChip(name, onRemove: { draft.categories.removeAll { $0 == name } })
                }
            }
            HStack {
                TextField("New group", text: $newGroup)
                    .onSubmit(addGroup)
                    .submitScope()
                Button("Add", action: addGroup)
                    .disabled(newGroup.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel(Text("Add group"))
                let others = groups.filter { !draft.categories.contains($0) }
                if !others.isEmpty {
                    Menu("Existing group") {
                        ForEach(others, id: \.self) { name in
                            Button(name) { draft.categories.append(name) }
                        }
                    }
                    .fixedSize()
                }
            }
        }
    }

    private func addGroup() {
        let name = newGroup.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        if !draft.categories.contains(name) { draft.categories.append(name) }
        newGroup = ""
    }
}

/// New contact: an editor in the detail pane, the book picker on top; nothing is written until Save, which
/// queues a `contactPut` and selects the new row.
struct ContactNewEditor: View {
    let request: ContactsBrowser.NewContactRequest

    @Environment(ContactsBrowser.self) private var browser
    @State private var draft: ContactDraft
    @State private var chosenBook: Int64?

    init(request: ContactsBrowser.NewContactRequest) {
        self.request = request
        var categories: [String] = []
        if case .group(let name) = request.scope { categories = [name] }
        _draft = State(initialValue: ContactDraft.new(uid: UUID().uuidString, categories: categories))
    }

    var body: some View {
        let login = browser.login(request.sessionId)
        let writable = login.books.filter {
            $0.isEnabled && !$0.isReadOnly && !ContactsListing.isRecentlyContacted($0)
        }
        let book =
            writable.first { $0.id == chosenBook }
            ?? ContactsActions.defaultBook(for: request.scope, books: login.books)
        ContactEditor(
            draft: $draft,
            groups: login.groups.map(\.name),
            people: ContactPerson.all(in: book?.id, of: login, but: draft.base.uid),
            title: String(localized: "New contact"),
            bookPicker: AnyView(bookPicker(writable, selected: book)),
            onCancel: { browser.endNewContact(created: nil) },
            onSave: { draft in
                if let book { save(draft, in: book) }
            }
        )
        .onChange(of: book?.id) { old, _ in
            // The line manager is somebody of the same book.
            if old != nil { draft.manager = nil }
        }
    }

    @ViewBuilder
    private func bookPicker(_ writable: [AddressBookRecord], selected: AddressBookRecord?) -> some View {
        if let selected {
            Picker("Address book", selection: Binding(get: { selected.id }, set: { chosenBook = $0 })) {
                ForEach(writable, id: \.id) { book in
                    Text(verbatim: book.displayName ?? book.url).tag(book.id)
                }
            }
        } else {
            Text("No address book of this account can be written to.").foregroundStyle(.secondary)
        }
    }

    /// Created from the Favorites list, the new contact is starred too — as a group list's
    /// new contact joins the group.
    private func save(_ draft: ContactDraft, in book: AddressBookRecord) {
        let starred = request.scope == .favorites
        Task {
            var created: Int64?
            await browser.perform(sessionId: request.sessionId) { actions, _ in
                created = try await actions.create(draft, in: book)
                if starred, let id = created, let record = try await actions.store.contact(id: id) {
                    try await actions.setFavorite(true, contact: record, in: book)
                }
            }
            browser.endNewContact(created: created)
        }
    }
}
