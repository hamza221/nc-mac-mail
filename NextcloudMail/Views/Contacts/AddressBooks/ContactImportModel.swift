// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import OSLog
import Observation

/// A signed-in login contacts can be imported into.
struct ContactImportLogin: Identifiable, Equatable {
    /// `AccountSession.id`.
    let id: String
    let identity: ServerIdentity
    /// What tells it from another one.
    let title: String
    /// Where its address books are when it has none to read that from.
    let fallbackHome: String

    static func all(_ accounts: [AccountSession]) -> [ContactImportLogin] {
        let labels = Disambiguation.labels(
            accounts.map { .init(name: $0.loginName, detail: nil, extras: [$0.server.host()]) })
        return zip(accounts, labels).map { account, label in
            ContactImportLogin(
                id: account.id, identity: account.identity, title: label.text,
                fallbackHome: AddressBookActions.fallbackHome(serverURL: account.server, userId: account.loginName))
        }
    }
}

/// Reads any number of contact files, says what importing each would do, and queues what the user chose
/// (ADR-0156). Nothing is written before ``start()``.
@MainActor
@Observable
final class ContactImportModel {
    enum Target: Hashable {
        case book(Int64)
        /// A new address book of this login, made for the import. Files that name the same one share it.
        case new(login: String)
    }

    /// What becomes of a contact the address book has already.
    enum Duplicates: Hashable { case update, skip }

    struct File: Identifiable {
        let id = UUID()
        let name: String
        let cards: [VCard]
        /// Cards in the file that cannot be read.
        let unreadable: Int
        /// Why the file gives nothing.
        let failure: String?
        var target: Target?
        var newBookName: String
        var duplicates = Duplicates.update
        /// How many of the cards are in the target already, or come with a file before this one.
        fileprivate(set) var known = 0

        var isUsable: Bool { !cards.isEmpty }
        var count: Int { duplicates == .skip ? cards.count - known : cards.count }
    }

    struct Result: Equatable {
        var imported = 0
        var skipped = 0
        /// Files whose address book could not be made or written to.
        var failures: [String] = []
        var wasStopped = false
    }

    enum Phase: Equatable {
        case choosing
        case importing(done: Int, of: Int)
        case finished(Result)
    }

    private(set) var files: [File] = []
    private(set) var phase = Phase.choosing
    /// Files being read or downloaded.
    private(set) var reading = 0
    /// Why a file from Nextcloud Files did not arrive.
    private(set) var failure: String?
    private(set) var books: [ContactImportLogin.ID: [AddressBookRecord]] = [:]

    let logins: [ContactImportLogin]
    /// The login it was opened for.
    let preferred: ContactImportLogin.ID?

    @ObservationIgnored private let store: MailStore
    @ObservationIgnored private let queue: @MainActor (ContactImportLogin.ID) -> MutationQueue?
    /// Runs many writes with one redraw of the login's list.
    @ObservationIgnored private let once: @MainActor (ContactImportLogin.ID, () async -> Void) async -> Void
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var work: Task<Void, Never>?

    init(
        logins: [ContactImportLogin], preferred: ContactImportLogin.ID? = nil, store: MailStore,
        queue: @escaping @MainActor (ContactImportLogin.ID) -> MutationQueue?,
        once: @escaping @MainActor (ContactImportLogin.ID, () async -> Void) async -> Void = { await $1() }
    ) {
        self.logins = logins
        self.preferred = preferred
        self.store = store
        self.queue = queue
        self.once = once
    }

    // MARK: - Address books

    /// Follows the address books of every login. For `.task`.
    func observe() async {
        await withTaskGroup(of: Void.self) { group in
            for login in logins { group.addTask { await self.observe(login) } }
        }
    }

    private func observe(_ login: ContactImportLogin) async {
        do {
            for try await row in store.observeLogin(for: login.identity) {
                guard let id = row?.id else { continue }
                for try await books in store.observeAddressBooks(loginId: id) {
                    self.books[login.id] = books
                    for index in files.indices where !isThere(files[index].target) {
                        files[index].target = defaultTarget
                    }
                    await count()
                }
                return
            }
        } catch {
            ContactsBrowser.logger.error(
                "import: observation stopped: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    func targets(of login: ContactImportLogin) -> [AddressBookRecord] {
        VCardImportPlan.targets(books[login.id] ?? [])
    }

    private func isThere(_ target: Target?) -> Bool {
        switch target {
        case .book(let id): logins.contains { targets(of: $0).contains { $0.id == id } }
        case .new: true
        case nil: false
        }
    }

    /// The book New contact uses, of the login this was opened for; a new one when none can be written to.
    /// Nil until a login's books are known.
    private var defaultTarget: Target? {
        let known = logins.filter { books[$0.id] != nil }
        guard let login = known.first(where: { $0.id == preferred }) ?? (preferred == nil ? known.first : nil) else {
            return nil
        }
        let book = ContactsActions.defaultBook(for: .all, books: books[login.id] ?? []) ?? targets(of: login).first
        return book?.id.map(Target.book) ?? .new(login: login.id)
    }

    // MARK: - Files

    func add(_ urls: [URL]) async {
        reading += 1
        defer { reading -= 1 }
        failure = nil
        for url in urls {
            let read = await Task.detached(priority: .userInitiated) { Self.read(url) }.value
            add(name: url.lastPathComponent, read)
        }
        await count()
    }

    /// Files of Nextcloud Files, which are downloaded first.
    func add(_ entries: [FilesEntry], from context: FilesContext?) async {
        failure = nil
        guard let context, let sync = context.sync else {
            return failure = FilesActionError.unavailable.message
        }
        reading += 1
        defer { reading -= 1 }
        for entry in entries where !entry.isFolder {
            switch await FilesActions.stage(
                entry, maximumBytes: Int64(VCardFileContents.maximumBytes), sync: sync, store: store,
                loginId: context.loginId)
            {
            case .success(let url):
                let read = await Task.detached(priority: .userInitiated) { Self.read(url) }.value
                try? FileManager.default.removeItem(at: url)
                add(name: entry.name, read)
            case .failure(let error): add(name: entry.name, .failure(Self.message(error)))
            }
        }
        await count()
    }

    func remove(_ file: File.ID) async {
        files.removeAll { $0.id == file }
        await count()
    }

    enum Reading: Sendable {
        case success(VCardFileContents)
        case failure(String)
    }

    private func add(name: String, _ read: Reading) {
        var (cards, unreadable): ([VCard], Int) = ([], 0)
        var failure: String?
        switch read {
        case .success(let contents):
            (cards, unreadable) = (contents.cards, contents.skippedCount)
            if cards.isEmpty {
                failure =
                    unreadable == 0
                    ? String(localized: "There are no contacts in this file.")
                    : String(localized: "No contact in this file can be read.")
            }
        case .failure(let text): failure = text
        }
        let stem = (name as NSString).deletingPathExtension
        files.append(
            File(
                name: name, cards: cards, unreadable: unreadable, failure: failure, target: defaultTarget,
                newBookName: stem.isEmpty ? String(localized: "Imported contacts") : stem))
    }

    nonisolated static func read(_ url: URL) -> Reading {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // One byte more than allowed answers whether it is too large, whatever its size claims.
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .failure(String(localized: "The file could not be opened."))
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: VCardFileContents.maximumBytes + 1) ?? Data() else {
            return .failure(String(localized: "The file could not be opened."))
        }
        do throws(VCardFileError) {
            return .success(try VCardFileReader.read(data))
        } catch {
            return switch error {
            case .tooLarge: .failure(String(localized: "This file is larger than 64 MB. Split it and try again."))
            case .tooManyCards(let maximum):
                .failure(
                    String(localized: "This file has more than \(maximum) contacts. Split it and try again."))
            case .unreadable:
                .failure(String(localized: "This is not a vCard, jCard or xCard file this app can read."))
            }
        }
    }

    private static func message(_ error: FilesActionError) -> String {
        error == .tooLarge
            ? String(localized: "This file is larger than 64 MB. Split it and try again.") : error.message
    }

    // MARK: - Choosing

    func choose(_ target: Target, for file: File.ID) async {
        change(file) { $0.target = target }
        await count()
    }

    func choose(_ duplicates: Duplicates, for file: File.ID) {
        change(file) { $0.duplicates = duplicates }
    }

    func rename(_ name: String, for file: File.ID) async {
        change(file) { $0.newBookName = name }
        await count()
    }

    private func change(_ id: File.ID, _ change: (inout File) -> Void) {
        guard let index = files.firstIndex(where: { $0.id == id }) else { return }
        change(&files[index])
    }

    /// The new book a file goes into, by name: two files with one name go into one book.
    nonisolated private struct NewBook: Hashable {
        let login: String
        let name: String

        init?(_ file: File) {
            guard case .new(let login) = file.target else { return nil }
            self.login = login
            name = file.newBookName.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// How many cards of each file the target has by then. The files before it count.
    private func count() async {
        generation += 1
        let current = generation
        var stored: [Int64: Set<String>] = [:]
        for case .book(let id)? in files.map(\.target) where stored[id] == nil {
            stored[id] = (try? await store.contactUIDs(addressBookId: id)) ?? []
        }
        guard current == generation else { return }
        var there: [AnyHashable: Set<String>] = [:]
        for index in files.indices {
            let file = files[index]
            let place: AnyHashable = NewBook(file).map(AnyHashable.init) ?? AnyHashable(file.target)
            var known = there[place] ?? { if case .book(let id) = file.target { stored[id] ?? [] } else { [] } }()
            // A UID that comes twice in one file is two contacts, and only the first is the one there.
            let uids = Set(file.cards.compactMap(VCardImportPlan.uid))
            files[index].known = uids.intersection(known).count
            known.formUnion(uids)
            there[place] = known
        }
    }

    var total: Int { files.filter(\.isUsable).reduce(0) { $0 + $1.count } }

    var canStart: Bool {
        phase == .choosing && reading == 0 && total > 0
            && files.filter(\.isUsable).allSatisfy { $0.target != nil && NewBook($0)?.name.isEmpty != true }
    }

    // MARK: - Importing

    func start() {
        guard canStart else { return }
        let total = total
        phase = .importing(done: 0, of: total)
        work = Task {
            var result = Result()
            var created: [NewBook: AddressBookRecord] = [:]
            for file in files where file.isUsable {
                guard !Task.isCancelled else { break }
                do {
                    try await run(file, created: &created, result: &result, total: total)
                } catch is CancellationError {
                    break
                } catch {
                    result.failures.append("\(file.name): \(AddressBookActions.message(for: error))")
                }
            }
            result.wasStopped = Task.isCancelled
            phase = .finished(result)
        }
    }

    /// What was queued stays queued.
    func stop() { work?.cancel() }

    /// For tests.
    func finish() async { await work?.value }

    private func run(
        _ file: File, created: inout [NewBook: AddressBookRecord], result: inout Result, total: Int
    ) async throws {
        guard
            let login = logins.first(where: { login in
                switch file.target {
                case .new(let id): login.id == id
                case .book(let id): targets(of: login).contains { $0.id == id }
                case nil: false
                }
            }), let loginId = try await store.login(for: login.identity)?.id
        else { throw ContactWriteError.noSuchAddressBook }
        let actions = AddressBookActions(loginId: loginId, store: store, queue: queue(login.id))

        let book: AddressBookRecord
        if let new = NewBook(file) {
            if let known = created[new] {
                book = known
            } else {
                // First in the queue, so that it is there when the cards come.
                let href = try await actions.create(
                    name: new.name, books: try await store.addressBooks(loginId: loginId),
                    fallbackHome: login.fallbackHome)
                guard
                    let made = try await store.addressBooks(loginId: loginId)
                        .first(where: { AddressBookActions.href($0) == href })
                else { throw ContactWriteError.noSuchAddressBook }
                (book, created[new]) = (made, made)
            }
        } else if case .book(let id) = file.target, let known = try await store.addressBook(id: id) {
            book = known
        } else {
            throw ContactWriteError.noSuchAddressBook
        }
        guard let bookId = book.id else { throw ContactWriteError.noSuchAddressBook }

        // Read now and not when it was counted: a file before this one may have brought some.
        let existing = try await store.contacts(addressBookId: bookId)
        let (cards, url) = (file.cards, book.url)
        let plan = try await Task.detached(priority: .userInitiated) {
            try VCardImportPlan.make(cards: cards, bookURL: url, existing: existing)
        }.value
        let items = file.duplicates == .skip ? plan.items.filter { $0.existing == nil } : plan.items
        result.skipped += plan.items.count - items.count

        let before = result.imported
        var failure: (any Error)?
        await once(login.id) {
            do {
                try await actions.importCards(items, into: book) { done in
                    result.imported = before + done
                    phase = .importing(done: before + done, of: total)
                }
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
    }

    // MARK: - Text

    static func text(_ result: Result) -> String {
        var parts = [
            result.imported == 1
                ? String(localized: "1 contact imported.") : String(localized: "\(result.imported) contacts imported.")
        ]
        if result.imported > 0 {
            parts.append(
                result.imported == 1
                    ? String(localized: "It reaches the server as soon as this Mac is online.")
                    : String(localized: "They reach the server as soon as this Mac is online."))
        }
        if result.skipped == 1 { parts.append(String(localized: "1 was there already and was skipped.")) }
        if result.skipped > 1 {
            parts.append(String(localized: "\(result.skipped) were there already and were skipped."))
        }
        return parts.joined(separator: " ")
    }

    /// `12 contacts · 1 cannot be read`
    static func summary(_ file: File) -> String {
        var parts = [
            file.cards.count == 1 ? String(localized: "1 contact") : String(localized: "\(file.cards.count) contacts")
        ]
        if file.unreadable == 1 { parts.append(String(localized: "1 cannot be read and is left out")) }
        if file.unreadable > 1 {
            parts.append(String(localized: "\(file.unreadable) cannot be read and are left out"))
        }
        return parts.joined(separator: " · ")
    }

    static func known(_ count: Int) -> String {
        count == 1
            ? String(localized: "1 of them is in this address book already.")
            : String(localized: "\(count) of them are in this address book already.")
    }
}
