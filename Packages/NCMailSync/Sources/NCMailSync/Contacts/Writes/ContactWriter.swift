// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
internal import NCMailCore
public import NCMailStore

/// Moving and cloning contacts, who an address book is shared with, and the social picture switch:
/// `queue.contacts`. Saving and deleting a card are `queue.perform(_:loginId:)`.
///
/// Each call changes the mirror and queues the request, so it works offline and nothing here waits
/// for the network. What the server refuses later is a ``ContactProblem``.
public struct ContactWriter: Sendable {
    let queue: MutationQueue
    var store: MailStore { queue.store }

    // MARK: - Contacts

    /// Moves contacts to another address book, of this login or of another one.
    ///
    /// Each keeps its row, its favourite and its picture. All that can be moved are moved together,
    /// and the answer says which stayed and why.
    ///
    /// Within one login this is a WebDAV MOVE. To another login the card is written there first, and
    /// deleted here only after that has succeeded (ADR-0153), also when the app quits in between.
    @discardableResult
    public func move(_ contactIds: [Int64], to addressBookId: Int64) async throws -> ContactMoveResult {
        guard let target = try await store.addressBook(id: addressBookId) else {
            throw ContactWriteError.noSuchAddressBook
        }
        guard !target.isReadOnly else { throw ContactWriteError.readOnly }
        var taken = try await store.contactUIDs(addressBookId: addressBookId)
        var books: [Int64: AddressBookRecord] = [addressBookId: target]
        var waiting: [Int64: [DAVWrite]] = [:]
        var result = ContactMoveResult()
        var units: [MutationQueue.Unit] = []

        for id in contactIds {
            guard let contact = try await store.contact(id: id) else {
                result.skipped.append(.init(contactId: id, reason: .gone))
                continue
            }
            if books[contact.addressBookId] == nil {
                books[contact.addressBookId] = try await store.addressBook(id: contact.addressBookId)
            }
            guard let source = books[contact.addressBookId] else { continue }
            if waiting[source.loginId] == nil {
                waiting[source.loginId] = try await queue.pendingDAVWrites(loginId: source.loginId)
            }
            let writes = waiting[source.loginId, default: []].filter { $0.hrefs.contains(contact.href) }
            let isArriving = writes.contains { $0.kind == .contactPut && $0.payload.transfer != nil }

            let refusal: ContactMoveResult.Reason? =
                if source.id == addressBookId {
                    .alreadyThere
                } else if !source.canRemoveCards {
                    .cannotBeRemoved
                } else if let uid = contact.uid, taken.contains(uid) {
                    .duplicate
                } else if source.loginId != target.loginId, isArriving {
                    .stillArriving
                } else {
                    nil
                }
            if let refusal {
                result.skipped.append(.init(contactId: id, reason: refusal))
                continue
            }
            if let uid = contact.uid { taken.insert(uid) }
            result.moved.append(id)
            if source.loginId == target.loginId {
                units.append(try await move(contact, from: source, to: target, among: writes))
            } else {
                units += try transfer(contact, from: source, to: target)
            }
        }
        if !units.isEmpty { try await queue.enqueue(units) }
        return result
    }

    private func move(
        _ contact: ContactRecord, from source: AddressBookRecord, to target: AddressBookRecord,
        among writes: [DAVWrite]
    ) async throws -> MutationQueue.Unit {
        // Back to where a waiting move takes it from, it gets its old name back: the server refuses a
        // card with the same UID under another name.
        var destination = try Self.newHref(in: target)
        let origin = writes.last { $0.kind == .contactMove }?.payload.address
        if let origin, let targetId = target.id, origin.addressBookId == targetId,
            try await store.contact(addressBookId: targetId, href: origin.href) == nil
        {
            destination = origin.href
        }
        var payload = Self.payload(for: contact, in: source)
        payload.destination = ContactAddress(href: destination, addressBookId: target.id)
        return unit(.contactMove, payload, moving: contact, to: payload.destination, forgetsETag: false)
    }

    /// The copy, the original's deletion that waits for it, and the favourite, which is not part of
    /// the card. In one transaction, so there is no moment with the card in neither place.
    private func transfer(
        _ contact: ContactRecord, from source: AddressBookRecord, to target: AddressBookRecord
    ) throws -> [MutationQueue.Unit] {
        let token = UUID().uuidString
        let destination = ContactAddress(href: try Self.newHref(in: target), addressBookId: target.id)
        var copy = DAVWritePayload(
            loginId: target.loginId, contactId: contact.id, body: contact.vcard, contactUID: contact.uid,
            before: DAVWriteSnapshot(existed: false))
        copy.address = destination
        copy.transfer = CalendarTransfer(token: token, partnerLoginId: source.loginId)
        var original = Self.payload(for: contact, in: source)
        // What the copy was made of. Only that may be deleted.
        original.body = contact.vcard
        original.transfer = CalendarTransfer(token: token, partnerLoginId: target.loginId)

        var units = [
            unit(.contactPut, copy, moving: contact, to: destination, forgetsETag: true),
            unit(.contactDelete, original),
        ]
        if contact.isFavorite {
            var star = DAVWritePayload(
                loginId: target.loginId, contactId: contact.id, enabled: true,
                before: DAVWriteSnapshot(body: contact.vcard, isFavorite: false))
            star.address = destination
            units.append(unit(.contactFavorite, star))
        }
        return units
    }

    /// Adds a copy of a contact to an address book, which may be the one it is in. The copy has a UID
    /// of its own and is not a favourite.
    ///
    /// - Returns: the row of the copy.
    @discardableResult
    public func clone(_ contactId: Int64, into addressBookId: Int64, now: Date = Date()) async throws -> Int64? {
        guard let contact = try await store.contact(id: contactId) else { throw ContactWriteError.noSuchContact }
        guard let target = try await store.addressBook(id: addressBookId) else {
            throw ContactWriteError.noSuchAddressBook
        }
        guard !target.isReadOnly else { throw ContactWriteError.readOnly }
        let payload = try ContactWriteHandler.clonePayload(of: contact, into: target, now: now)
        try await queue.perform(.contactPut(payload), loginId: target.loginId)
        guard let href = payload.href else { return nil }
        return try await store.contact(addressBookId: addressBookId, href: href)?.id
    }

    // MARK: - Shares

    /// Shares one of the login's own address books, or changes what somebody may do in it.
    ///
    /// The row is there at once with ``AddressBookShareRecord/pendingChange``, and has none any more
    /// when the server has done it. A share the server does not allow becomes a ``ContactProblem``.
    ///
    /// - Parameter principal: `principal:principals/users/alice`, as
    ///   ``AddressBookShareRecord/principal``.
    public func share(
        _ addressBookId: Int64, with principal: String, displayName: String? = nil, canWrite: Bool
    ) async throws {
        let book = try await ownBook(addressBookId)
        try await queue.perform(
            .addressBookShare(
                DAVWritePayload(
                    loginId: book.loginId, addressBookId: book.id, href: try Self.path(of: book),
                    displayName: displayName, sharee: principal, shareReadOnly: !canWrite)),
            loginId: book.loginId)
    }

    /// Lets somebody edit a shared address book, or only read it from now on.
    public func setAccess(_ share: AddressBookShareRecord, canWrite: Bool) async throws {
        try await self.share(
            share.addressBookId, with: share.principal, displayName: share.displayName, canWrite: canWrite)
    }

    /// Takes a share back. The row stays with ``AddressBookShareRecord/PendingChange/removing`` until
    /// the server has done it: until then the other person still sees the contacts.
    public func unshare(_ share: AddressBookShareRecord) async throws {
        let book = try await ownBook(share.addressBookId)
        try await queue.perform(
            .addressBookUnshare(
                DAVWritePayload(
                    loginId: book.loginId, addressBookId: book.id, href: try Self.path(of: book),
                    displayName: share.displayName, sharee: share.principal)),
            loginId: book.loginId)
    }

    /// Leaves an address book somebody shared with this login. Nothing changes for them. The server may
    /// refuse when it was shared through a group, and then this is a ``ContactProblem``.
    public func leave(_ addressBookId: Int64) async throws {
        guard let book = try await store.addressBook(id: addressBookId) else {
            throw ContactWriteError.noSuchAddressBook
        }
        guard book.canBeLeft else { throw ContactWriteError.notShared }
        try await queue.perform(
            .addressBookDelete(
                DAVWritePayload(loginId: book.loginId, addressBookId: book.id, href: try Self.path(of: book))),
            loginId: book.loginId)
    }

    // MARK: - Settings

    /// The `preference` key of ``setUpdatesPicturesFromSocialNetworks(_:loginId:)``. The value is `yes`
    /// or `no`, as the server spells it, and nil until it has been read.
    public static let socialPicturesKey = "contacts.enableSocialSync"

    /// Whether the server updates pictures from social networks once a week, live. Nil until it has been
    /// read. Ask `ServerFeature.socialPictureSetting` whether there is such a job at all.
    public static func observeUpdatesPicturesFromSocialNetworks(
        loginId: Int64, in store: MailStore
    ) -> AsyncThrowingStream<Bool?, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await value in store.observePreferenceValue(key: socialPicturesKey, loginId: loginId) {
                        continuation.yield(value.map { $0 == "yes" })
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Switches the weekly job on or off (ADR-0158).
    public func setUpdatesPicturesFromSocialNetworks(_ isOn: Bool, loginId: Int64) async throws {
        try await queue.perform(
            .contactSocialSetting(DAVWritePayload(loginId: loginId, enabled: isOn)), loginId: loginId)
    }

    // MARK: - Building

    private func ownBook(_ id: Int64) async throws -> AddressBookRecord {
        guard let book = try await store.addressBook(id: id) else { throw ContactWriteError.noSuchAddressBook }
        // Recently contacted is the login's own as well, and nobody's to give away.
        guard book.sharedBy == nil, !book.isReadOnly else { throw ContactWriteError.notOwner }
        return book
    }

    private func unit(
        _ kind: OperationKind, _ payload: DAVWritePayload, moving contact: ContactRecord? = nil,
        to destination: ContactAddress? = nil, forgetsETag: Bool = false
    ) -> MutationQueue.Unit {
        var rows: [RowEffect] = []
        if let id = contact?.id, let destination, let bookId = destination.addressBookId {
            rows = [
                .moveContact(id: id, addressBookId: bookId, href: destination.href, forgetsETag: forgetsETag)
            ]
        }
        let now = queue.configuration.now()
        return MutationQueue.Unit(
            record: PendingOperationRecord(
                kind: kind.rawValue, loginId: payload.loginId,
                payloadJSON: (try? OperationPayload(dav: payload).encoded()) ?? "{}", createdAt: now,
                baseSyncedAt: now),
            effect: LocalEffect(messageIds: [], rows: rows))
    }

    static func payload(for contact: ContactRecord, in book: AddressBookRecord) -> DAVWritePayload {
        DAVWritePayload(
            loginId: book.loginId, addressBookId: contact.addressBookId, contactId: contact.id, href: contact.href,
            etag: contact.etag, contactUID: contact.uid,
            before: DAVWriteSnapshot(
                existed: true, body: contact.vcard, etag: contact.etag, isFavorite: contact.isFavorite))
    }

    /// Host-relative with a trailing slash, as a multistatus spells it.
    static func path(of book: AddressBookRecord) throws -> String {
        guard let path = URL(string: book.url)?.path(percentEncoded: true), !path.isEmpty else {
            throw ContactWriteError.noSuchAddressBook
        }
        return path.hasSuffix("/") ? path : path + "/"
    }

    /// A name nobody has. Whatever is found there after a lost answer is then ours.
    private static func newHref(in book: AddressBookRecord) throws -> String {
        try path(of: book) + UUID().uuidString + ".vcf"
    }
}

/// What became of a move of several contacts.
public struct ContactMoveResult: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        /// It is in that address book.
        case alreadyThere
        /// Its address book does not let cards out: it is shared read-only, or is the server's own.
        case cannotBeRemoved
        /// The address book has this contact already, by its UID.
        case duplicate
        /// It has only just been moved here from another login, and is not on this server yet.
        case stillArriving
        /// It is not in the mirror any more.
        case gone
    }

    public struct Skipped: Sendable, Equatable {
        public var contactId: Int64
        public var reason: Reason

        public init(contactId: Int64, reason: Reason) {
            self.contactId = contactId
            self.reason = reason
        }
    }

    /// In the order they were asked for.
    public var moved: [Int64] = []
    public var skipped: [Skipped] = []

    public init(moved: [Int64] = [], skipped: [Skipped] = []) {
        self.moved = moved
        self.skipped = skipped
    }
}

/// Why nothing was queued. Nothing has changed.
public enum ContactWriteError: Error, Sendable, Equatable {
    case noSuchContact
    case noSuchAddressBook
    /// Nothing can be written to the address book.
    case readOnly
    /// Only its owner says who an address book is shared with.
    case notOwner
    /// It is not an address book somebody shared with this login.
    case notShared
    /// The stored card cannot be read.
    case unreadable
    /// A contact is not any more what the merge was made from. Look again.
    case changed
    /// A contact has only just been moved here from another login, and is not on this server yet.
    case stillArriving
}

extension AddressBookRecord {
    /// Whether somebody shared it with this login, which can therefore leave it.
    public var canBeLeft: Bool {
        sharedBy.map { !$0.hasPrefix("principals/system/") } ?? false
    }
}

extension MutationQueue {
    /// Moving and cloning contacts, sharing address books, and the settings of contacts.
    public nonisolated var contacts: ContactWriter { ContactWriter(queue: self) }

    /// A payload made from a record that was read some time ago, with what is true now.
    ///
    /// An editor or a menu holds the contact as it was opened. It may have been moved since, and a write
    /// to its old address would create it there again.
    func prepared(_ payload: DAVWritePayload, for kind: OperationKind) async throws -> DAVWritePayload {
        var payload = payload
        if kind.isContactCard {
            guard let id = payload.contactId, let current = try await store.contact(id: id),
                current.href != payload.href || current.addressBookId != payload.addressBookId,
                let book = try await store.addressBook(id: current.addressBookId)
            else { return payload }
            payload.address = ContactAddress(href: current.href, addressBookId: current.addressBookId)
            payload.loginId = book.loginId
            // Not its ETag. The payload's text comes from the version it was opened at, and with a newer
            // ETag the server would take it over somebody else's change instead of answering 412.
            return payload
        }
        switch kind {
        case .addressBookDelete:
            if let id = payload.addressBookId { payload.before.addressBook = try await store.addressBook(id: id) }
        case .addressBookShare, .addressBookUnshare:
            guard let id = payload.addressBookId, let sharee = payload.sharee else { break }
            payload.before.share = try await store.addressBookShares(addressBookId: id)
                .first { $0.principal == sharee }
        case .contactSocialSetting:
            payload.before.isEnabled =
                try await store.preferenceValue(key: ContactWriter.socialPicturesKey, loginId: payload.loginId)
                .map { $0 == "yes" }
        default:
            break
        }
        return payload
    }
}
