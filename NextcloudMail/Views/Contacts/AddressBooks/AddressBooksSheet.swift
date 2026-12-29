// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI
import UniformTypeIdentifiers

/// Every address book of one login, enabled or not: the on/off toggle, rename, share, export,
/// copy the CardDAV URL, delete, and a field to create one. Each change is a queued write that
/// shows in the list at once ([ux-spec.md](../../../../docs/product/ux-spec.md#address-books-import-merge-ws-36)).
struct AddressBooksSheet: View {
    let sessionId: String

    @Environment(AppSession.self) private var session
    @Environment(ContactsBrowser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme

    @State private var newName = ""
    @State private var renaming: Int64?
    @State private var renameText = ""
    @State private var sharing: SharedBook?
    @State private var deleting: AddressBookRecord?
    @State private var leaving: AddressBookRecord?
    /// How many each book is shared with.
    @State private var shares: [Int64: Int] = [:]
    @State private var export: VCardFile?
    @State private var status: String?

    var body: some View {
        let model = browser.login(sessionId)
        let labels = Self.switchLabels(model.books)
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text("Address books").font(.headline)
            List {
                ForEach(model.books, id: \.url) { book in
                    row(book, switchLabel: labels[book.url] ?? "")
                }
            }
            .frame(minHeight: 220)
            .task(id: sharing == nil ? model.books : []) { await countShares(model.books) }
            HStack {
                TextField(String(localized: "New address book"), text: $newName)
                    .onSubmit { create(model: model) }
                Button("Create") { create(model: model) }
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let status {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            if let addresses = CardDAVAddresses(
                account: session.accounts.first { $0.id == sessionId }, books: model.books)
            {
                Divider()
                Text("Other apps and devices").font(.headline).accessibilityAddTraits(.isHeader)
                VStack(spacing: theme.metrics.spacing.standard) {
                    CopyableAddress(title: "CardDAV address", address: addresses.server)
                    CopyableAddress(title: "Server address for iOS and macOS", address: addresses.principal)
                }
                .labeledContentStyle(StackedLabelStyle())
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(theme.metrics.spacing.comfortable)
        .frame(width: 560)
        .frame(minHeight: 420)
        .sheet(item: $sharing) { item in
            AddressBookShareSheet(
                sessionId: sessionId,
                model: AddressBookSharing(
                    item.book, store: browser.store, queue: browser.actions(sessionId: sessionId)?.queue,
                    drainer: session.engine.loginDrainer(sessionId: sessionId)))
        }
        .fileExporter(
            isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }),
            document: export, contentType: .vCard, defaultFilename: export?.name
        ) { result in
            if case .failure(let error) = result {
                ContactsBrowser.logger.error(
                    "address book export not written: \(String(describing: type(of: error)), privacy: .public)")
                status = String(localized: "The address book could not be exported.")
            }
        }
        .confirmationDialog(
            String(localized: "Delete \(deleting?.displayName ?? String(localized: "this address book"))?"),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let book = deleting { run { try await $0.delete(book) } }
                deleting = nil
            }
        } message: {
            Text("Every contact in it is deleted from the server too, as soon as this Mac is online.")
        }
        .confirmationDialog(
            String(localized: "Unshare \(leaving?.displayName ?? String(localized: "this address book")) from you?"),
            isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }),
            titleVisibility: .visible, presenting: leaving
        ) { book in
            Button("Unshare from Me", role: .destructive) { run { try await $0.leave(book) } }
        } message: { book in
            let name = book.displayName ?? String(localized: "This address book")
            let owner = Self.ownerName(book) ?? ""
            Text("“\(name)” goes from your address books. \(owner) keeps it, with every contact.")
        }
    }

    @ViewBuilder
    private func row(_ book: AddressBookRecord, switchLabel: String) -> some View {
        let isOwn = book.sharedBy == nil
        let isRecent = ContactsListing.isRecentlyContacted(book)
        HStack(spacing: theme.metrics.spacing.standard) {
            Toggle(
                isOn: Binding(
                    get: { book.isEnabled },
                    set: { value in run { try await $0.setEnabled(value, book: book) } })
            ) {
                Text(verbatim: switchLabel)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
            .help(book.isEnabled ? String(localized: "Shown in Contacts") : String(localized: "Hidden from Contacts"))
            VStack(alignment: .leading) {
                if renaming != nil, renaming == book.id {
                    TextField(String(localized: "Name"), text: $renameText)
                        .onSubmit { commitRename(book) }
                        .onExitCommand { renaming = nil }
                } else {
                    Text(book.displayName ?? String(localized: "Address book"))
                }
                if let description = book.bookDescription {
                    Text(verbatim: description).font(.callout).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(subtitle(book)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Rename") {
                    renameText = book.displayName ?? ""
                    renaming = book.id
                }
                .disabled(!isOwn || isRecent)
                Button("Share…") { sharing = SharedBook(book: book) }
                    .disabled(!isOwn || isRecent)
                Button("Export…") { prepareExport(book) }
                Button("Copy CardDAV URL") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(book.url, forType: .string)
                    status = String(localized: "CardDAV URL copied.")
                }
                Divider()
                if book.canBeLeft {
                    Button("Unshare from me…", role: .destructive) { leaving = book }
                } else {
                    Button("Delete…", role: .destructive) { deleting = book }
                        .disabled(!isOwn || isRecent)
                }
            } label: {
                MailSymbol.more.view(size: .small, label: .text("Actions for this address book"))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .accessibilityElement(children: .contain)
    }

    private static func ownerName(_ book: AddressBookRecord) -> String? {
        book.sharedBy.map(AddressBookSharing.lastPart)
    }

    /// Each switch's accessible name by book URL. Two books may share a name — everyone's own is
    /// "Contacts" — so those also say whose they are, or which address they have.
    static func switchLabels(_ books: [AddressBookRecord]) -> [String: String] {
        let labels = Disambiguation.labels(
            books.map { book in
                Disambiguation.Item(
                    name: book.displayName ?? String(localized: "Address book"),
                    extras: [
                        ownerName(book).map { String(localized: "shared by \($0)") },
                        book.url.split(separator: "/").last.map(String.init),
                    ])
            })
        return Dictionary(
            zip(books, labels).map { ($0.url, String(localized: "Show \($1.text) in Contacts")) },
            uniquingKeysWith: { first, _ in first })
    }

    private func subtitle(_ book: AddressBookRecord) -> String {
        let contacts = browser.login(sessionId).entries.filter { $0.record.addressBookId == book.id }
        var parts: [String] = []
        if let name = Self.ownerName(book) { parts.append(String(localized: "Shared by \(name)")) }
        if book.isReadOnly { parts.append(String(localized: "Read-only")) }
        if book.isEnabled {
            let groups = Set(contacts.flatMap(\.categories)).count
            parts.append(
                contacts.count == 1 ? String(localized: "1 contact") : String(localized: "\(contacts.count) contacts"))
            if groups > 0 {
                parts.append(groups == 1 ? String(localized: "1 group") : String(localized: "\(groups) groups"))
            }
        } else {
            parts.append(String(localized: "Hidden"))
        }
        if let count = book.id.flatMap({ shares[$0] }), count > 0 {
            parts.append(String(localized: "Shared with \(count)"))
        }
        return parts.joined(separator: " · ")
    }

    private func countShares(_ books: [AddressBookRecord]) async {
        var counts: [Int64: Int] = [:]
        for id in books.filter({ $0.sharedBy == nil }).compactMap(\.id) {
            counts[id] = (try? await browser.store.addressBookShares(addressBookId: id))?.count
        }
        if !Task.isCancelled, !books.isEmpty { shares = counts }
    }

    private func create(model: ContactsLoginModel) {
        let name = newName
        let fallback = session.accounts.first { $0.id == sessionId }.map {
            AddressBookActions.fallbackHome(serverURL: $0.server, userId: $0.loginName)
        }
        run { actions in
            try await actions.create(name: name, books: model.books, fallbackHome: fallback)
            newName = ""
        }
    }

    private func commitRename(_ book: AddressBookRecord) {
        let name = renameText
        renaming = nil
        run { try await $0.rename(book, to: name) }
    }

    /// Reads every card of the book from the mirror — disabled books included, which the
    /// login model does not parse — then opens the save panel.
    private func prepareExport(_ book: AddressBookRecord) {
        guard let id = book.id else { return }
        let store = browser.store
        Task {
            do {
                let records = try await store.contacts(addressBookId: id)
                let data = await Task.detached(priority: .userInitiated) { VCardExport.data(records) }.value
                export = VCardFile(data: data, name: VCardExport.fileName(book.displayName))
            } catch {
                ContactsBrowser.logger.error(
                    "address book export read failed: \(String(describing: type(of: error)), privacy: .public)")
                status = String(localized: "The address book could not be exported.")
            }
        }
    }

    private func run(_ work: @escaping (AddressBookActions) async throws -> Void) {
        Task {
            guard let actions = browser.actions(sessionId: sessionId) else {
                status = AddressBookActions.message(for: AddressBookActions.Failure.noQueue)
                return
            }
            do {
                try await work(AddressBookActions(actions))
                status = nil
            } catch {
                status = AddressBookActions.message(for: error)
            }
        }
    }
}

/// A `.vcf` for `fileExporter`.
nonisolated struct VCardFile: FileDocument {
    static let readableContentTypes: [UTType] = [.vCard]
    let data: Data
    let name: String

    init(data: Data, name: String) {
        self.data = data
        self.name = name
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
        name = configuration.file.filename ?? ""
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

extension AddressBookActions {
    /// The sentence a refused write shows.
    static func message(for error: any Error) -> String {
        switch error {
        case Failure.noQueue, ContactsActions.Failure.noQueue:
            String(localized: "Sign in to this account to edit contacts.")
        case Failure.readOnly, ContactsActions.Failure.readOnly, ContactWriteError.readOnly:
            String(localized: "This address book is read-only.")
        case Failure.notOwner, ContactWriteError.notOwner:
            String(localized: "Only the owner of a shared address book can change it.")
        case Failure.noHome:
            String(localized: "There is no address book home to create it in.")
        case Failure.emptyName:
            String(localized: "Enter a name.")
        case ContactWriteError.noSuchAddressBook:
            String(localized: "This address book is not here any more.")
        case ContactWriteError.noSuchContact:
            String(localized: "This contact is not here any more.")
        case ContactWriteError.unreadable:
            String(localized: "This contact cannot be read.")
        case ContactWriteError.changed:
            String(localized: "One of these contacts has just changed. Look at the choices again.")
        case ContactWriteError.stillArriving:
            String(
                localized: "One of these contacts is still on its way from your other account. Try again in a moment.")
        default:
            {
                ContactsBrowser.logger.error(
                    "address book write not queued: \(String(describing: type(of: error)), privacy: .public)")
                return String(localized: "The change could not be saved.")
            }()
        }
    }
}

/// The book the share sheet is open for; the record has no `Identifiable` of its own.
private struct SharedBook: Identifiable {
    let book: AddressBookRecord
    var id: String { book.url }
}

/// The lines of a label above each other, and what can be done with them on the trailing side.
private struct StackedLabelStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) { configuration.label }
            Spacer()
            configuration.content
        }
    }
}

/// Where other apps find the contacts of a login, as web Contacts shows it in its settings.
struct CardDAVAddresses: Equatable {
    /// For an app that looks for the address books itself.
    let server: URL
    /// The user's own address, which Apple's Contacts asks for.
    let principal: URL

    /// Nil until an address book has said what the server calls the user, which is not always the login name.
    init?(account: AccountSession?, books: [AddressBookRecord]) {
        guard let account,
            let user = books.lazy.compactMap({ book -> String? in
                guard let home = book.url.range(of: "/addressbooks/users/") else { return nil }
                return book.url[home.upperBound...].split(separator: "/").first.map(String.init)
            }).first
        else { return nil }
        let base = account.server.absoluteString
        let root = base + (base.hasSuffix("/") ? "" : "/") + "remote.php/dav"
        // As text: the user's part is encoded already.
        guard let server = URL(string: root), let principal = URL(string: "\(root)/principals/users/\(user)/") else {
            return nil
        }
        (self.server, self.principal) = (server, principal)
    }
}
