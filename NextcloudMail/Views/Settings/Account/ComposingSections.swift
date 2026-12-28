// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI

/// §8.3 Writing mode: saved on change through the queue. The radio follows the store, so a
/// refused patch rolls back with the row rather than leaving the control lying.
struct WritingModeSection: View {
    let model: AccountSettingsModel
    let account: AccountRecord

    var body: some View {
        Section {
            Picker(
                String(localized: "Writing mode"),
                selection: Binding(
                    get: {
                        account.editorMode == AccountEditorMode.plain
                            ? AccountEditorMode.plain : AccountEditorMode.rich
                    },
                    set: { mode in Task { await model.patch(AccountPatch(editorMode: mode)) } }
                )
            ) {
                Text("Plain text").tag(AccountEditorMode.plain)
                Text("Rich text").tag(AccountEditorMode.rich)
            }
            .pickerStyle(.radioGroup)
        } header: {
            Text("Writing mode")
        }
    }
}

/// §8.3 Signature: per identity, edited in the composer's own editor, saved through the queue.
struct SignatureSection: View {
    let model: AccountSettingsModel
    let account: AccountRecord

    /// nil is the account's own signature; otherwise an alias's local id, which survives the
    /// server giving a new alias its real one.
    @State private var identity: Int64?
    @State private var editor = SignatureEditorModel()
    /// "Signature saved" answers a save this page saw on its way. The store keeps the last
    /// outcome, and one from last week is not news.
    @State private var savedHere = false
    @State private var confirmsLoss = false
    @State private var providers = EditorProviders()
    @State private var picksImage = false
    @State private var filesError: String?
    @Environment(AppSession.self) private var session

    var body: some View {
        Form {
            Section {
                Toggle(
                    String(localized: "Place signature above quoted text"),
                    isOn: Binding(
                        get: { account.signatureAboveQuote },
                        set: { value in Task { await model.patch(AccountPatch(signatureAboveQuote: value)) } }
                    ))
                if !model.aliases.isEmpty {
                    Picker(String(localized: "Identity"), selection: $identity) {
                        Text("\(account.name) (\(account.emailAddress))").tag(Int64?.none)
                        ForEach(model.aliases, id: \.id) { alias in
                            Text("\(alias.name ?? alias.email) (\(alias.email))").tag(alias.id)
                        }
                    }
                }
            } header: {
                Text("Signature")
            }
            Section {
                ComposerEditor(
                    document: editor.document, providers: providers, onFileDrop: editor.insert, scrollsToolbar: true,
                    placeholder: String(localized: "Signature …"), editorLabel: String(localized: "Signature"),
                    onInsertImageFromFiles: { picksImage = true }
                )
                .frame(maxWidth: 520, minHeight: 180, idealHeight: 220, maxHeight: 220)
                .frame(maxWidth: .infinity)
                notes
                SettingsStatusLine(status: status)
                buttons
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
        .onChange(of: identity) { _, _ in load() }
        .onChange(of: model.aliases.map(\.id)) { _, ids in
            if let identity, !ids.contains(identity) { self.identity = nil }
        }
        .onChange(of: storedSignature) { _, signature in
            editor.storedSignatureChanged(to: signature, editorMode: account.editorMode)
        }
        .onChange(of: model.signatureSave) { _, state in
            if case .pending = state { savedHere = true }
            editor.saveStateChanged(to: state, stored: storedSignature, editorMode: account.editorMode)
        }
        .task { await loadProviders() }
        .sheet(isPresented: $picksImage) {
            FilesPicker(accountId: account.id, mode: .files(filter: .images, multiple: false)) { choice in
                guard case .files(let entries) = choice, let entry = entries.first else { return }
                Task {
                    filesError = await FilesActions.insertImage(
                        entry, accountId: account.id, into: editor.document, session: session)?.message
                }
            }
        }
        .alert(
            String(localized: "Could not insert image"),
            isPresented: Binding(get: { filesError != nil }, set: { if !$0 { filesError = nil } })
        ) {
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(filesError ?? "")
        }
        .task(id: aliasRemoteId) { await model.observeSignatureSave(aliasRemoteId: aliasRemoteId) }
        .task(id: editor.document.revision) {
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { editor.measure() }
        }
        .confirmationDialog(String(localized: "Save a simplified signature?"), isPresented: $confirmsLoss) {
            Button(String(localized: "Save anyway"), role: .destructive) { Task { await save() } }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(
                "Style sheets, embedded media or nested quotes that this editor cannot show will be removed from the signature."
            )
        }
    }

    @ViewBuilder
    private var notes: some View {
        if SignatureRules.isLarge(editor.current) {
            NCNoteCard(.warning) {
                Text(
                    "This signature is larger than 2 MB, usually because an image is embedded in it. "
                        + "It is added to every message you send and may slow down the editor.")
            }
        }
        if SignatureRules.overridesPlainText(editor.current, editorMode: account.editorMode) {
            NCNoteCard(.warning) {
                Text(
                    "This signature contains images. New messages will use rich text, even though "
                        + "your writing mode is set to plain text.")
            }
        }
        if editor.losesContent {
            NCNoteCard(.warning) {
                Text(
                    "This signature contains a style sheet, embedded media or nested quotes that this editor cannot show. "
                        + "Messages still use it unchanged. Edit it in the web client to keep them.")
            }
        }
        if editor.changedElsewhere {
            NCNoteCard(.info) {
                Text("This signature was changed somewhere else. Saving replaces that version with yours.")
            }
        }
    }

    private var buttons: some View {
        HStack {
            BusyButton(title: String(localized: "Save signature"), isDisabled: !editor.isEdited) {
                if editor.losesContent {
                    confirmsLoss = true
                } else {
                    await save()
                }
            }
            if !(storedSignature ?? "").isEmpty {
                BusyButton(title: String(localized: "Delete"), role: .destructive) {
                    await submit(nil)
                }
            }
        }
    }

    /// `@` and `/`, as in the composer and the web's signature editor.
    private func loadProviders() async {
        guard let login = await PeopleLogin.resolve(store: session.store, accountId: account.id) else { return }
        let engine = session.engine
        let smartPicker = StoreSmartPickerProvider(store: session.store, loginId: login.loginId) { term in
            guard let fetcher = engine.serverResults(sessionId: login.sessionId) else { return }
            Task { await fetcher.requestSmartPicker(term: term) }
        }
        let mentions = await RecipientSuggestionProvider.make(session: session, accountId: account.id)
        await mentions?.prepare()
        providers = EditorProviders(mentions: mentions, smartPicker: smartPicker)
    }

    private var status: SettingsStatus? {
        switch model.signatureSave {
        case .idle: nil
        case .pending(let isRetrying):
            isRetrying
                ? .failure(
                    String(
                        localized: "The signature has not reached the server yet. It will be sent again automatically.")
                )
                : nil
        case .saved: savedHere && !editor.isEdited ? .success(String(localized: "Signature saved")) : nil
        case .failed(let message):
            .failure(
                [String(localized: "The server did not accept the signature."), message]
                    .compactMap(\.self).joined(separator: " "))
        }
    }

    private var alias: AliasRecord? {
        identity.flatMap { id in model.aliases.first { $0.id == id } }
    }

    private var aliasRemoteId: Int64? { alias?.remoteId }

    private var storedSignature: String? {
        identity == nil ? account.signature : alias?.signature
    }

    private func load() {
        savedHere = false
        editor.load(storedSignature, editorMode: account.editorMode)
    }

    private func save() async {
        switch editor.save() {
        case .unchanged: load()
        case .write(let value): await submit(value)
        }
    }

    private func submit(_ value: String?) async {
        let operation: MailOperation
        if identity == nil {
            operation = .setSignature(value)
        } else if let aliasRemoteId {
            operation = .setAliasSignature(aliasRemoteId: aliasRemoteId, signature: value)
        } else {
            return
        }
        // Before the write lands, or its own echo from the store would look like someone else's.
        editor.submitted(value)
        if await !model.perform(operation) {
            editor.saveStateChanged(
                to: .failed(message: nil), stored: storedSignature, editorMode: account.editorMode)
        }
    }
}

/// §8.3 Default folders: six pickers, each saved on change, and under Sent the web's
/// "Save a copy of sent messages" switch where the account offers it. The switch follows
/// the row, so a refused patch rolls it back.
struct DefaultFoldersSection: View {
    let model: AccountSettingsModel
    let account: AccountRecord
    @Environment(AppSession.self) private var session

    var body: some View {
        let offersSaveSentCopy = AccountFacts(account).offersSaveSentCopy
        Section {
            ForEach(DefaultFolder.allCases) { role in
                InlineMailboxPicker(
                    title: role.title,
                    accountId: account.id,
                    store: session.store,
                    selection: Binding(
                        get: { model.localMailboxId(remote: role.remoteId(in: account)) },
                        set: { local in Task { await model.setDefaultFolder(role, localMailboxId: local) } }
                    )
                )
                if role == .sent, offersSaveSentCopy {
                    Toggle(
                        String(localized: "Save a copy of sent messages"),
                        isOn: Binding(
                            get: { account.saveSentCopy },
                            set: { value in Task { await model.patch(AccountPatch(saveSentCopy: value)) } }
                        ))
                }
            }
        } header: {
            Text("Default folders")
        } footer: {
            Text(
                "The folders to use for drafts, sent messages, deleted messages, archived messages, snoozed messages and junk messages."
            )
        }
    }
}

/// §8.3 Automatic trash deletion: saved one second after the last keystroke.
struct TrashRetentionSection: View {
    let model: AccountSettingsModel
    let account: AccountRecord

    @State private var text: String
    @State private var pending: Task<Void, Never>?

    /// The field starts from the row, so it needs no `onAppear` inside the shared form.
    init(model: AccountSettingsModel, account: AccountRecord) {
        self.model = model
        self.account = account
        _text = State(initialValue: TrashRetention.text(account.trashRetentionDays))
    }

    var body: some View {
        Section {
            TextField(
                String(localized: "Days after which messages in Trash will automatically be deleted:"), text: $text
            )
            .onChange(of: text) { _, value in schedule(value) }
            if TrashRetention.days(from: text) == nil {
                Text("Enter a whole number of days, 0 or more.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Automatic trash deletion")
        } footer: {
            Text(
                "Disable trash retention by leaving the field empty or setting it to 0. Only mails deleted "
                    + "after enabling trash retention will be processed.")
        }
    }

    private func schedule(_ value: String) {
        pending?.cancel()
        guard let days = TrashRetention.days(from: value),
            days != (account.trashRetentionDays ?? 0)
        else { return }
        pending = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await model.patch(AccountPatch(trashRetentionDays: days))
        }
    }
}

/// §8.3 Folder search, §8 Classification, §8.3 Calendar: one switch each, saved on change.
struct SwitchSection: View {
    let model: AccountSettingsModel
    let account: AccountRecord
    let section: AccountSettingsSection

    var body: some View {
        Section {
            Toggle(label, isOn: Binding(get: { value }, set: { save($0) }))
        } header: {
            Text(section.title)
        }
    }

    private var label: String {
        switch section {
        case .folderSearch: String(localized: "Enable mail body search")
        case .classification: String(localized: "Enable mark as important classification")
        default: String(localized: "Automatically create tentative appointments in calendar")
        }
    }

    private var value: Bool {
        switch section {
        case .folderSearch: account.searchBody
        case .classification: account.classificationEnabled
        default: account.imipCreate
        }
    }

    private func save(_ on: Bool) {
        let patch =
            switch section {
            case .folderSearch: AccountPatch(searchBody: on)
            case .classification: AccountPatch(classificationEnabled: on)
            default: AccountPatch(imipCreate: on)
            }
        Task { await model.patch(patch) }
    }
}
