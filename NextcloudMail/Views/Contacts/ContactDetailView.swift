// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The detail column for a Contacts selection: the new-contact editor, the multi-selection
/// pane, one contact, or nothing ([ux-spec.md](../../../docs/product/ux-spec.md#contacts-ws-35)).
struct ContactsDetailColumn: View {
    let sessionId: String
    let scope: ContactsScope

    @Environment(ContactsBrowser.self) private var browser

    var body: some View {
        switch browser.detailPane(sessionId: sessionId) {
        case .newContact(let request):
            ContactNewEditor(request: request).id(request.id)
        case .batch:
            ContactsMultiSelectionView(sessionId: sessionId)
        case .contact(let id):
            ContactDetailView(contactId: id, sessionId: sessionId).id(id)
        case .nothing:
            ContentUnavailableView {
                Label {
                    Text("No contact selected")
                } icon: {
                    MailSymbol.account.view(size: .large, label: .decorative)
                }
            }
        }
    }
}

/// More than one contact selected: how many, and the batch actions.
struct ContactsMultiSelectionView: View {
    let sessionId: String

    @Environment(ContactsBrowser.self) private var browser
    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(spacing: theme.metrics.spacing.standard) {
            MailSymbol.allContacts.view(size: .large, label: .decorative)
            Text("\(browser.selection.count) contacts selected").font(.title3)
            ContactBatchActions(sessionId: sessionId)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One contact, live from the mirror: the card while viewing, the editor while editing.
@MainActor
@Observable
final class ContactDetailModel {
    let contactId: Int64
    private(set) var record: ContactRecord?
    private(set) var card: VCard?
    private(set) var hasLoaded = false
    private let store: MailStore

    init(contactId: Int64, store: MailStore) {
        self.contactId = contactId
        self.store = store
    }

    func run() async {
        do {
            for try await record in store.observeContact(id: contactId) {
                self.record = record
                card = record.flatMap { try? VCardParser.parse($0.vcard).first }
                hasLoaded = true
            }
        } catch {
            ContactsBrowser.logger.error(
                "contact observation ended: \(String(describing: type(of: error)), privacy: .public)")
        }
    }
}

struct ContactDetailView: View {
    let contactId: Int64
    let sessionId: String

    @Environment(AppSession.self) private var session
    @Environment(ContactsBrowser.self) private var browser

    var body: some View {
        ContactDetailContent(
            model: ContactDetailModel(contactId: contactId, store: session.store),
            login: browser.login(sessionId))
    }
}

private struct ContactDetailContent: View {
    /// A draft and the row it was made from. A sync can replace the row while the editor is open; saving
    /// over the old one lets the queue join the two (ADR-0082), where the new one would lose its changes.
    private struct Editing {
        var draft: ContactDraft
        let record: ContactRecord
    }

    private enum Sheet: Identifiable {
        case crop(CGImage)
        case fullSize(NSImage)
        case files
        case qrCode(VCard, name: String)

        var id: String {
            switch self {
            case .crop: "crop"
            case .fullSize: "fullSize"
            case .files: "files"
            case .qrCode: "qrCode"
            }
        }
    }

    @State private var model: ContactDetailModel
    let login: ContactsLoginModel

    @Environment(AppSession.self) private var session
    @Environment(ContactsBrowser.self) private var browser
    @State private var editing: Editing?
    @State private var sheet: Sheet?
    @State private var export: VCardFile?

    init(model: ContactDetailModel, login: ContactsLoginModel) {
        _model = State(initialValue: model)
        self.login = login
    }

    var body: some View {
        // A ZStack, not a Group: modifiers on a Group go to its children, and while the card is
        // loading there are none, so the `.task` that loads it never started and a clicked
        // contact stayed a blank pane.
        ZStack {
            if let record = model.record, let card = model.card {
                if let editing {
                    ContactEditor(
                        draft: Binding(
                            get: { self.editing?.draft ?? editing.draft }, set: { self.editing?.draft = $0 }),
                        groups: login.groups.map(\.name),
                        people: ContactPerson.all(in: record.addressBookId, of: login, but: record.uid),
                        title: String(localized: "Edit contact"),
                        onCancel: { self.editing = nil },
                        onSave: { save($0, over: editing.record) })
                } else {
                    ContactCardView(
                        record: record, card: card, book: login.book(id: record.addressBookId), login: login
                    ) { perform($0, record: record, card: card) }
                    .editsWhenAdded(record) { perform(.edit, record: record, card: card) }
                }
            } else if model.hasLoaded {
                ContentUnavailableView {
                    Label {
                        Text("This contact is no longer here")
                    } icon: {
                        MailSymbol.account.view(size: .large, label: .decorative)
                    }
                }
            } else {
                // Loading: the mirror answers in milliseconds, so nothing to draw.
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await model.run() }
        .sheet(item: $sheet) { content(of: $0) }
        .fileExporter(
            isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }),
            document: export, contentType: .vCard, defaultFilename: export?.name
        ) { _ in }
    }

    @ViewBuilder
    private func content(of sheet: Sheet) -> some View {
        switch sheet {
        case .crop(let image):
            ContactPhotoCropSheet(image: image) { data in
                self.sheet = nil
                if let data { change { $0.photo = .set(data, subtype: "jpeg") } }
            }
        case .fullSize(let image):
            ContactPhotoFullSizeSheet(image: image, onDownload: download) { self.sheet = nil }
        case .files:
            FilesPicker(sessionId: login.sessionId, mode: .files(filter: .images, multiple: false)) { choice in
                if case .files(let entries) = choice, let entry = entries.first { Task { await take(entry) } }
            }
        case .qrCode(let card, let name):
            ContactQRCodeSheet(card: card, name: name)
        }
    }

    private func perform(_ action: ContactCardAction, record: ContactRecord, card: VCard) {
        switch action {
        case .edit: editing = Editing(draft: ContactDraft(card: card), record: record)
        case .repair(let repaired): save(ContactDraft(card: repaired), over: record)
        case .export: export = VCardFile(data: VCardExport.data([record]), name: VCardExport.fileName(name(card)))
        case .qrCode: sheet = .qrCode(card, name: name(card))
        case .birthdayCalendar(let isExcluded): change { $0.isExcludedFromBirthdayCalendar = isExcluded }
        case .uploadPicture: if let data = ContactPhotoTools.chooseImage() { crop(data) }
        case .pictureFromFiles: sheet = .files
        case .removePicture: change { $0.photo = .removed }
        case .downloadPicture: download()
        case .showPicture:
            if let image = card.photo?.data.flatMap(NSImage.init(data:)) { sheet = .fullSize(image) }
        case .socialPicture(let network):
            guard let book = login.book(id: record.addressBookId) else { return }
            Task {
                await browser.perform(sessionId: login.sessionId) { actions, _ in
                    try await actions.fetchSocialAvatar(network: network, contact: record, in: book)
                }
            }
        }
    }

    private func name(_ card: VCard) -> String { ContactDraft(card: card).effectiveFormattedName }

    private func save(_ draft: ContactDraft, over record: ContactRecord) {
        guard let book = login.book(id: record.addressBookId) else { return }
        Task {
            await browser.perform(sessionId: login.sessionId) { actions, _ in
                try await actions.save(draft, over: record, in: book)
            }
            editing = nil
        }
    }

    /// One change to the card as it is now, saved at once.
    private func change(_ edit: (inout ContactDraft) -> Void) {
        guard let record = model.record, let card = model.card else { return }
        var draft = ContactDraft(card: card)
        edit(&draft)
        save(draft, over: record)
    }

    // MARK: - Picture

    private func crop(_ data: Data) {
        if let image = ContactPhotoTools.cgImage(data) {
            sheet = .crop(image)
        } else {
            browser.failure = String(localized: "This picture cannot be read.")
        }
    }

    private func take(_ entry: FilesEntry) async {
        switch await ContactPhotoTools.picture(entry, sessionId: login.sessionId, session: session) {
        case .success(let data): crop(data)
        case .failure(let error): browser.failure = error.message
        }
    }

    private func download() {
        guard let card = model.card, let photo = card.photo, let data = photo.data else { return }
        ContactPhotoTools.save(data, suggestedName: "\(name(card)).\(ContactPhotoTools.fileExtension(photo))")
    }
}
