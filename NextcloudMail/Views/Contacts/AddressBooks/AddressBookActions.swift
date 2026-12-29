// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync

/// The address-book, import and merge writes, as queued operations like every other contact
/// write (ADR-0069, ADR-0096): each lands in the mirror at once and reaches the server when
/// the drainer runs, so all of them work offline.
@MainActor
struct AddressBookActions {
    enum Failure: Error, Equatable {
        case noQueue
        case readOnly
        /// The book is another user's share: only its owner can rename, share or delete it.
        case notOwner
        case noHome
        case emptyName
    }

    let loginId: Int64
    let store: MailStore
    let queue: MutationQueue?

    init(_ actions: ContactsActions) {
        loginId = actions.loginId
        store = actions.store
        queue = actions.queue
    }

    init(loginId: Int64, store: MailStore, queue: MutationQueue?) {
        self.loginId = loginId
        self.store = store
        self.queue = queue
    }

    // MARK: - Address books

    /// MKCOL (extended) of a new book under the login's address-book home. Answers its href.
    @discardableResult
    func create(name: String, books: [AddressBookRecord], fallbackHome: String?) async throws -> String {
        guard let queue else { throw Failure.noQueue }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.emptyName }
        guard let href = Self.newCollectionHref(name: trimmed, books: books, fallbackHome: fallbackHome) else {
            throw Failure.noHome
        }
        let payload = DAVWritePayload(
            loginId: loginId, href: href, displayName: trimmed, before: DAVWriteSnapshot(existed: false))
        try await queue.perform(.addressBookCreate(payload), loginId: loginId)
        return href
    }

    func rename(_ book: AddressBookRecord, to name: String) async throws {
        guard let queue else { throw Failure.noQueue }
        guard book.sharedBy == nil else { throw Failure.notOwner }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.emptyName }
        guard trimmed != book.displayName else { return }
        let payload = DAVWritePayload(
            loginId: loginId, addressBookId: book.id, href: Self.href(book), displayName: trimmed,
            before: DAVWriteSnapshot(displayName: book.displayName))
        try await queue.perform(.addressBookUpdate(payload), loginId: loginId)
    }

    /// Web Contacts' per-book toggle: `oc:enabled` on the collection, so it follows the user
    /// to the browser and every other client.
    func setEnabled(_ enabled: Bool, book: AddressBookRecord) async throws {
        guard let queue else { throw Failure.noQueue }
        guard enabled != book.isEnabled else { return }
        let payload = DAVWritePayload(
            loginId: loginId, addressBookId: book.id, href: Self.href(book), enabled: enabled,
            before: DAVWriteSnapshot(displayName: book.displayName))
        try await queue.perform(.addressBookUpdate(payload), loginId: loginId)
    }

    /// Shares the book with a user or group. Sharing again with the same one changes what they may do.
    func share(_ book: AddressBookRecord, with sharee: ShareeSuggestion, canWrite: Bool = false) async throws {
        guard let queue else { throw Failure.noQueue }
        guard book.sharedBy == nil else { throw Failure.notOwner }
        guard let id = book.id else { throw ContactWriteError.noSuchAddressBook }
        try await queue.contacts.share(
            id, with: Self.principal(for: sharee), displayName: sharee.displayName, canWrite: canWrite)
    }

    /// Ends this login's access to a book somebody shared with it. Their book stays as it is.
    func leave(_ book: AddressBookRecord) async throws {
        guard let queue else { throw Failure.noQueue }
        guard let id = book.id else { throw ContactWriteError.noSuchAddressBook }
        try await queue.contacts.leave(id)
    }

    /// Creates "Contacts" when the server has been asked for the address books and none can be written to,
    /// as web Contacts does when it opens. The name is not translated: the address is made from it, and the
    /// server translates this one itself.
    @discardableResult
    func createMissingBook(books: [AddressBookRecord], fallbackHome: String?) async throws -> Bool {
        guard let queue, Self.needsBook(books) else { return false }
        // One that is being created or deleted is an answer already.
        let waiting = try await queue.pendingDAVWrites(loginId: loginId)
        guard !waiting.contains(where: { [.addressBookCreate, .addressBookDelete].contains($0.kind) }) else {
            return false
        }
        try await create(name: "Contacts", books: books, fallbackHome: fallbackHome)
        return true
    }

    /// Whether nothing can be written to. Not before a sync has said so: an empty mirror knows nothing.
    nonisolated static func needsBook(_ books: [AddressBookRecord]) -> Bool {
        books.contains { $0.lastSyncAt != nil } && VCardImportPlan.targets(books).isEmpty
    }

    func delete(_ book: AddressBookRecord) async throws {
        guard let queue else { throw Failure.noQueue }
        guard book.sharedBy == nil else { throw Failure.notOwner }
        let payload = DAVWritePayload(
            loginId: loginId, addressBookId: book.id, href: Self.href(book),
            before: DAVWriteSnapshot(displayName: book.displayName))
        try await queue.perform(.addressBookDelete(payload), loginId: loginId)
    }

    // MARK: - Cards

    /// Queues one `contactPut` per card, reporting progress after each. The queue has no batch
    /// verb and does not need one: each card is its own request on the wire anyway, and a
    /// row per card is what lets Discard and conflicts work per contact.
    func importCards(
        _ items: [VCardImportPlan.Item], into book: AddressBookRecord, progress: (Int) -> Void
    ) async throws {
        guard let queue else { throw Failure.noQueue }
        guard !book.isReadOnly else { throw Failure.readOnly }
        guard let bookId = book.id else { throw Failure.noHome }
        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            let payload = VCardImportPlan.payload(item, loginId: loginId, addressBookId: bookId)
            try await queue.perform(.contactPut(payload), loginId: loginId)
            progress(index + 1)
        }
    }

    /// Saves the merged card over `kept`, deletes `other` once the server has it, and then moves the result
    /// when it is to stay in another address book.
    ///
    /// - Returns: why it could not be moved, when it could not. The two are merged all the same.
    @discardableResult
    func merge(
        _ plan: ContactMergePlan, kept: ContactRecord, other: ContactRecord, into addressBookId: Int64? = nil,
        now: Date = Date()
    ) async throws -> ContactMoveResult.Reason? {
        guard let queue else { throw Failure.noQueue }
        try await queue.contacts.merge(other, into: kept, as: plan.merged(now: now))
        guard let addressBookId, addressBookId != kept.addressBookId, let id = kept.id else { return nil }
        return try await queue.contacts.move([id], to: addressBookId).skipped.first?.reason
    }

    // MARK: - Pure helpers

    /// The collection's host-relative path, as a multistatus spells it.
    nonisolated static func href(_ book: AddressBookRecord) -> String {
        guard let url = URL(string: book.url) else { return book.url }
        var path = url.path(percentEncoded: true)
        if !path.hasSuffix("/") { path += "/" }
        return path
    }

    /// `<home>/<slug>/` for a new book. The home is the parent of any listed book (they all
    /// live in the login's `addressbooks/users/<id>/`, shares included); with none listed,
    /// `fallbackHome`. The slug is the name lowercased with anything but letters, digits, `-`
    /// and `_` turned into `-`, numbered when taken.
    nonisolated static func newCollectionHref(
        name: String, books: [AddressBookRecord], fallbackHome: String?
    ) -> String? {
        let paths = books.map(href)
        let home: String
        if let first = paths.first {
            var parts = first.split(separator: "/", omittingEmptySubsequences: true)
            guard !parts.isEmpty else { return nil }
            parts.removeLast()
            home = "/" + parts.joined(separator: "/") + "/"
        } else if let fallbackHome {
            home = fallbackHome.hasSuffix("/") ? fallbackHome : fallbackHome + "/"
        } else {
            return nil
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_")
        var slug = String(
            String.UnicodeScalarView(
                name.lowercased().unicodeScalars.map { allowed.contains($0) ? $0 : "-" }))
        while slug.contains("--") { slug = slug.replacingOccurrences(of: "--", with: "-") }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if slug.isEmpty { slug = "addressbook" }
        let taken = Set(paths.map { $0.lowercased() })
        var candidate = home + slug + "/"
        var number = 2
        while taken.contains(candidate.lowercased()) {
            candidate = home + slug + "-\(number)/"
            number += 1
        }
        return candidate
    }

    /// `principals/users/<id>` or `principals/groups/<id>`, with the `principal:` scheme the
    /// share POST's `href` takes.
    static func principal(for sharee: ShareeSuggestion) -> String {
        let kind = sharee.type == "group" ? "groups" : "users"
        // A `+` would reach the server as a space.
        let id = Endpoint<Data>.escape(sharee.shareWith)
        return "principal:principals/\(kind)/\(id)"
    }

    /// The login's address-book home when it has no book to derive it from:
    /// `<server path>/remote.php/dav/addressbooks/users/<login>/`.
    nonisolated static func fallbackHome(serverURL: URL, userId: String) -> String {
        var base = serverURL.path(percentEncoded: true)
        if base.hasSuffix("/") { base.removeLast() }
        let user = userId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? userId
        return base + "/remote.php/dav/addressbooks/users/\(user)/"
    }
}
