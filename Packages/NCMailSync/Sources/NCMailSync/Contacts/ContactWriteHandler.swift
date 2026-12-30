// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailCore
public import NCMailNet
public import NCMailStore
internal import OSLog

/// The queue's `DAVWriteHandling` for one login: the local effect of each DAV kind, the
/// request, the 412 recovery, and Discard (ADR-0069, ADR-0082).
///
/// The queue owns order, persistence, backoff and the popover. This owns what a write means
/// to the mirror's rows and what to do when the server's copy moved on.
public struct ContactWriteHandler: DAVWriteHandling {
    private let store: MailStore
    private let client: DAVClient
    private let sender: DAVWriteSender
    private let conflicts: ContactConflictLog
    private let afterSend: @Sendable (DAVWrite) async -> Void
    private let now: @Sendable () -> Date

    /// - Parameter afterSend: called when the server has something to read back: after a write of an
    ///   address book, its shares or a picture, and after any write was discarded, because a sync leaves
    ///   alone what a queued write covers. The app wakes ``ContactsSync``.
    public init(
        store: MailStore,
        client: DAVClient,
        conflicts: ContactConflictLog = ContactConflictLog(),
        afterSend: @escaping @Sendable (DAVWrite) async -> Void = { _ in },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.client = client
        sender = DAVWriteSender(client: client)
        self.conflicts = conflicts
        self.afterSend = afterSend
        self.now = now
    }

    // MARK: - Building a write

    /// The payload for saving `card` into a book: the full text, the base ETag, the
    /// edited property names and the `before` snapshot. `existing` nil creates a card at
    /// `newHref` (the caller picks the file name, `<UID>.vcf` like web Contacts).
    public static func putPayload(
        loginId: Int64,
        addressBookId: Int64,
        existing: ContactRecord?,
        card: VCard,
        newHref: String? = nil
    ) -> DAVWritePayload {
        let base = existing.flatMap { try? VCardParser.parse($0.vcard).first }
        return DAVWritePayload(
            loginId: loginId,
            addressBookId: addressBookId,
            contactId: existing?.id,
            href: existing?.href ?? newHref,
            body: String(decoding: VCardSerializer.serialize(card), as: UTF8.self),
            etag: existing?.etag,
            editedProperties: ContactMerge.editedProperties(from: base, to: card),
            before: DAVWriteSnapshot(existed: existing != nil, body: existing?.vcard, etag: existing?.etag)
        )
    }

    /// The payload for marking `contact` a favourite or not (ADR-0092). `before` carries the
    /// whole card, not only the flag, because a later delete folds this row in and inherits
    /// its snapshot as the thing Discard restores.
    public static func favoritePayload(loginId: Int64, contact: ContactRecord, favorite: Bool) -> DAVWritePayload {
        DAVWritePayload(
            loginId: loginId,
            addressBookId: contact.addressBookId,
            contactId: contact.id,
            href: contact.href,
            etag: contact.etag,
            enabled: favorite,
            before: DAVWriteSnapshot(
                existed: true, body: contact.vcard, etag: contact.etag, isFavorite: contact.isFavorite)
        )
    }

    /// The payload asking the server to fetch `contact`'s picture from `network`. Nil when
    /// the card has no `UID`, which the Contacts app's route names cards by.
    public static func socialAvatarPayload(
        loginId: Int64, contact: ContactRecord, bookURL: String, network: String
    ) -> DAVWritePayload? {
        guard let uid = contact.uid, !uid.isEmpty else { return nil }
        return DAVWritePayload(
            loginId: loginId,
            addressBookId: contact.addressBookId,
            contactId: contact.id,
            collectionHref: bookURL,
            href: contact.href,
            socialNetwork: network.lowercased(),
            contactUID: uid,
            before: DAVWriteSnapshot(existed: true, body: contact.vcard, etag: contact.etag)
        )
    }

    /// The payload for a copy of `contact` in `book`, which may be the one it is in: the same card with
    /// a UID of its own. `COPY` would leave two cards that claim to be one contact (ADR-0153).
    public static func clonePayload(
        of contact: ContactRecord, into book: AddressBookRecord, uid: String = UUID().uuidString, now: Date = Date()
    ) throws -> DAVWritePayload {
        guard var card = try? VCardParser.parse(contact.vcard).first else { throw ContactWriteError.unreadable }
        guard let bookId = book.id else { throw ContactWriteError.noSuchAddressBook }
        card.setProperty("UID", to: uid)
        card.setProperty("REV", to: now.formatted(.iso8601.dateSeparator(.omitted).timeSeparator(.omitted)))
        return putPayload(
            loginId: book.loginId, addressBookId: bookId, existing: nil, card: card,
            newHref: try ContactWriter.path(of: book) + uid + ".vcf")
    }

    // MARK: - DAVWriteHandling

    public func apply(_ write: DAVWrite) async throws {
        let payload = write.payload
        switch write.kind {
        case .contactPut:
            guard let bookId = payload.addressBookId, let href = payload.href, let body = payload.body else { return }
            let existing = try await liveContact(payload)
            try await writeLocal(
                body: body, href: href, etag: existing?.etag ?? payload.etag, bookId: bookId, previous: existing)
        case .contactDelete:
            guard let bookId = payload.addressBookId, let href = payload.href else { return }
            try await store.deleteContact(addressBookId: bookId, href: href)
            try await ContactAvatars.update(store: store, now: now(), new: nil, previousVCard: payload.before.body)
        case .addressBookCreate:
            guard let href = payload.href else { return }
            var books = try await store.addressBooks(loginId: payload.loginId)
            let url = collectionURLString(client.resolve(href: href))
            guard !books.contains(where: { $0.url == url }) else { return }
            books.append(
                AddressBookRecord(
                    loginId: payload.loginId, url: url, displayName: payload.displayName,
                    isEnabled: payload.enabled ?? true, position: books.count))
            try await store.syncAddressBooks(books, loginId: payload.loginId)
        case .addressBookUpdate:
            try await updateBook(payload, displayName: payload.displayName, enabled: payload.enabled)
        case .addressBookDelete:
            guard let href = payload.href else { return }
            let url = collectionURLString(client.resolve(href: href))
            let books = try await store.addressBooks(loginId: payload.loginId)
            try await store.syncAddressBooks(books.filter { $0.url != url }, loginId: payload.loginId)
        case .contactFavorite:
            guard let favorite = payload.enabled, let contact = try await liveContact(payload),
                let id = contact.id
            else { return }
            try await store.setContactFavorite(favorite, contactId: id)
        case .addressBookShare:
            guard let bookId = payload.addressBookId, let sharee = payload.sharee else { return }
            try await store.setAddressBookShare(
                AddressBookShareRecord(
                    addressBookId: bookId, principal: sharee,
                    displayName: payload.displayName ?? payload.before.share?.displayName,
                    canWrite: payload.shareReadOnly == false, pendingChange: .saving),
                principal: sharee, addressBookId: bookId)
        case .addressBookUnshare:
            guard let bookId = payload.addressBookId, let sharee = payload.sharee, var share = payload.before.share
            else { return }
            share.pendingChange = .removing
            try await store.setAddressBookShare(share, principal: sharee, addressBookId: bookId)
        case .contactSocialSetting:
            guard let isOn = payload.enabled else { return }
            try await setSocialPictures(isOn, loginId: payload.loginId)
        default:
            // A move is applied in the queue's own transaction. For a picture from a social network
            // there is nothing to show until the server has it.
            return
        }
    }

    public func send(_ write: DAVWrite) async throws {
        switch write.kind {
        case .contactPut:
            try await sendPut(write)
        case .contactDelete:
            try await sendDelete(write)
        case .contactMove:
            try await sendMove(write)
        case .contactFavorite:
            guard let href = write.payload.href, let favorite = write.payload.enabled else { throw DAVError.notFound }
            do {
                try await client.setFavorite(client.resolve(href: href), favorite)
            } catch DAVError.notFound {
                // The card is gone on the server; its delete will reach the mirror, and a
                // favourite of nothing is nothing to retry.
                ContactsLog.contacts.notice("favourite \(write.operationId, privacy: .public): card gone, dropped")
            }
        case .contactSocialAvatar:
            let payload = write.payload
            guard let network = payload.socialNetwork, let uid = payload.contactUID,
                let collection = payload.collectionHref, let bookURI = Self.collectionURI(collection)
            else { throw DAVError.notFound }
            try await client.fetchSocialAvatar(network: network, addressBookURI: bookURI, contactUID: uid)
            // The server rewrote PHOTO: a pass now brings the new card in.
            await afterSend(write)
        case .contactSocialSetting:
            guard let isOn = write.payload.enabled else { throw DAVError.notFound }
            try await client.setUpdatesPicturesFromSocialNetworks(isOn)
        case .addressBookCreate:
            do {
                try await sender.send(write)
            } catch DAVError.collectionConflict(405, _) {
                // It exists: an earlier attempt arrived and only its answer was lost.
            }
            await afterSend(write)
        case .addressBookShare, .addressBookUnshare:
            try await sender.send(write)
            try await settleShare(write)
            await afterSend(write)
        default:
            try await sender.send(write)
            await afterSend(write)
        }
    }

    /// The last path segment of a collection URL or href — the address book URI the Contacts
    /// app's routes take (`…/addressbooks/users/alice/contacts/` → `contacts`).
    static func collectionURI(_ collection: String) -> String? {
        let path = URL(string: collection)?.path(percentEncoded: false) ?? collection
        return path.split(separator: "/").last.map(String.init)
    }

    public func revert(_ write: DAVWrite) async {
        let payload = write.payload
        do {
            switch write.kind {
            case .contactPut:
                guard let bookId = payload.addressBookId, let href = payload.href else { return }
                let current = try await liveContact(payload)
                if payload.before.existed, let body = payload.before.body {
                    // Where it is now: a move of it may still be waiting.
                    try await writeLocal(
                        body: body, href: current?.href ?? href, etag: payload.before.etag,
                        bookId: current?.addressBookId ?? bookId, previous: current)
                } else {
                    try await store.deleteContact(addressBookId: bookId, href: href)
                    try await ContactAvatars.update(store: store, now: now(), new: nil, previousVCard: current?.vcard)
                }
            case .contactDelete:
                guard let bookId = payload.addressBookId, let href = payload.href, let body = payload.before.body else {
                    return
                }
                // There is a row when a move to another login is taken back, and it stays the same one.
                let current = try await store.contact(addressBookId: bookId, href: href)
                try await writeLocal(
                    body: body, href: href, etag: payload.before.etag, bookId: bookId, previous: current,
                    isFavorite: payload.before.isFavorite)
            case .addressBookCreate:
                guard let href = payload.href else { return }
                let url = collectionURLString(client.resolve(href: href))
                let books = try await store.addressBooks(loginId: payload.loginId)
                try await store.syncAddressBooks(books.filter { $0.url != url }, loginId: payload.loginId)
            case .addressBookUpdate:
                // `before` has no enabled field: the toggle is put back by inverting it.
                try await updateBook(
                    payload, displayName: payload.before.displayName, enabled: payload.enabled.map { !$0 })
            case .addressBookDelete:
                // The cards went with the row; a fresh row has no token, so the next pass
                // brings them all back.
                guard let href = payload.href else { return }
                var books = try await store.addressBooks(loginId: payload.loginId)
                books.append(
                    payload.before.addressBook
                        ?? AddressBookRecord(
                            loginId: payload.loginId, url: collectionURLString(client.resolve(href: href)),
                            displayName: payload.before.displayName, position: books.count))
                try await store.syncAddressBooks(books, loginId: payload.loginId)
            case .contactFavorite:
                guard let favorite = payload.before.isFavorite, let contact = try await liveContact(payload),
                    let id = contact.id
                else { return }
                try await store.setContactFavorite(favorite, contactId: id)
            case .addressBookShare, .addressBookUnshare:
                guard let bookId = payload.addressBookId, let sharee = payload.sharee else { return }
                try await store.setAddressBookShare(
                    payload.before.share, principal: sharee, addressBookId: bookId)
            case .contactSocialSetting:
                try await setSocialPictures(payload.before.isEnabled, loginId: payload.loginId)
            default:
                break
            }
            if write.kind.isContactCard {
                // The server may have changed the card meanwhile, and the sync left it alone.
                let books = [payload.addressBookId, payload.destinationAddressBookId]
                try await store.forgetAddressBookSyncTokens(Set(books.compactMap(\.self)))
            }
            await afterSend(write)
        } catch {
            ContactsLog.contacts.error(
                "revert of \(write.operationId, privacy: .public) failed: \(String(describing: type(of: error)), privacy: .public)"
            )
        }
    }

    // MARK: - contactPut

    /// PUT with the base ETag; without one, only if there is no card at that address yet, because a card
    /// whose ETag is not known may have been changed by somebody else. On 412 the per-property
    /// reapply onto the server's copy and one more PUT; a second 412 throws, and the queue parks the
    /// row as a conflict.
    private func sendPut(_ write: DAVWrite) async throws {
        let payload = write.payload
        guard let href = payload.href, let body = payload.body else { throw DAVError.notFound }
        let url = client.resolve(href: href)
        do {
            let etag = try await client.put(
                url, data: Data(body.utf8), contentType: Self.vcardType, ifMatch: payload.etag,
                createOnly: payload.etag == nil)
            try await recordSent(payload, sent: body, stored: body, etag: etag)
            return
        } catch DAVError.preconditionFailed {
            ContactsLog.contacts.info("contact write \(write.operationId, privacy: .public): 412, reapplying")
        }

        let server = try await fetchServerCopy(url)
        guard let local = try? VCardParser.parse(body).first else {
            throw DAVError.invalidResponse("queued vCard does not parse")
        }
        let merged: String
        let ifMatch: String?
        if let server, let serverCard = try? VCardParser.parse(server.text).first {
            let base = payload.before.body.flatMap { try? VCardParser.parse($0).first }
            let result = ContactMerge.reapply(
                local: local, onto: serverCard, base: base, editedProperties: payload.editedProperties)
            if !result.conflicts.isEmpty {
                await conflicts.record(
                    .init(
                        operationId: write.operationId, addressBookId: payload.addressBookId,
                        contactId: payload.contactId,
                        outcome: .localWon(properties: result.conflicts), at: now()))
            }
            merged = String(decoding: VCardSerializer.serialize(result.merged), as: UTF8.self)
            ifMatch = server.etag
        } else {
            // Deleted on the server while edited here: the edit is the user's latest word,
            // so the card is created again with what they saw.
            merged = body
            ifMatch = nil
        }

        do {
            let etag = try await client.put(
                url, data: Data(merged.utf8), contentType: Self.vcardType, ifMatch: ifMatch,
                createOnly: ifMatch == nil)
            try await recordSent(payload, sent: body, stored: merged, etag: etag)
        } catch DAVError.preconditionFailed {
            await conflicts.record(
                .init(
                    operationId: write.operationId, addressBookId: payload.addressBookId, contactId: payload.contactId,
                    outcome: .gaveUp, at: now()))
            throw DAVError.preconditionFailed
        }
    }

    /// After a successful PUT: the local row takes the stored text and the new ETag — but
    /// only if the user has not edited it again meanwhile, in which case that newer write
    /// is queued with the old ETag and will run its own reapply. A card that was moved
    /// meanwhile stays where it is.
    private func recordSent(_ payload: DAVWritePayload, sent: String, stored: String, etag: String?) async throws {
        guard let bookId = payload.addressBookId, let href = payload.href else { return }
        guard let current = try await liveContact(payload), let id = current.id else {
            // Deleted meanwhile, and the deletion is waiting; anything else is for the next sync.
            return
        }
        // No ETag means the server may have rewritten the card (sabre does for 4.0); nil
        // makes the next sync refetch it.
        let row = try localRow(body: stored, href: href, etag: etag, bookId: bookId, isFavorite: current.isFavorite)
        if try await store.settle(
            contactId: id, holding: sent, with: row.record, emails: row.emails, phones: row.phones,
            memberUids: row.memberUids, search: row.search)
        {
            try await ContactAvatars.update(store: store, now: now(), new: row, previousVCard: current.vcard)
        }
    }

    // MARK: - contactDelete

    /// DELETE with the base ETag, wherever an earlier move may have left the card. A 412 means the
    /// server's copy is newer: the user's delete still wins, against the fresh ETag, and that is
    /// logged. It does not win when the delete is the end of a move to another login or of a merge,
    /// because the copy does not have what is new here.
    private func sendDelete(_ write: DAVWrite) async throws {
        let payload = write.payload
        guard let href = payload.href else { throw DAVError.notFound }
        for place in [href] + (payload.via ?? []) where try await delete(place, for: write) { return }
    }

    /// - Returns: false when there is nothing at `href`.
    private func delete(_ href: String, for write: DAVWrite) async throws -> Bool {
        let payload = write.payload
        let url = client.resolve(href: href)
        do {
            try await client.delete(url, ifMatch: payload.etag)
            return true
        } catch DAVError.notFound {
            return false
        } catch DAVError.preconditionFailed {
            // Also the answer for a card that is gone (measured).
            guard let server = try await fetchServerCopy(url) else { return false }
            let isCopied = payload.transfer?.isCopied == true || payload.mergedInto != nil
            if isCopied, let copied = payload.body, !ContactMerge.isSameContent(copied, server.text) {
                throw ContactStop(reason: .changedSinceCopied)
            }
            func log(_ outcome: ContactConflictLog.Entry.Outcome) async {
                await conflicts.record(
                    .init(
                        operationId: write.operationId, addressBookId: payload.addressBookId,
                        contactId: payload.contactId, outcome: outcome, at: now()))
            }
            await log(.deletedNewer)
            do {
                try await client.delete(url, ifMatch: server.etag)
            } catch DAVError.preconditionFailed {
                await log(.gaveUp)
                throw DAVError.preconditionFailed
            }
            return true
        }
    }

    // MARK: - contactMove

    /// MOVE with the ETag of what the user sees. Where a card is and what it says do not conflict, so
    /// a 412 is answered with the server's newer card moved instead, once.
    ///
    /// Every step can be repeated: an answer may have been lost after the server acted, and a fold of
    /// several moves may find the card at a stop in between.
    private func sendMove(_ write: DAVWrite) async throws {
        let payload = write.payload
        guard let href = payload.href, let destinationHref = payload.destinationHref else { throw DAVError.notFound }
        let source = client.resolve(href: href)
        let destination = client.resolve(href: destinationHref)

        if href != destinationHref {
            // An edit sent before the move has changed the ETag, and the row has the new one.
            let etag = try await liveContact(payload)?.etag ?? payload.etag
            do {
                return try await client.move(source, to: destination, ifMatch: etag)
            } catch DAVError.preconditionFailed {
                // Changed, gone, or arrived earlier (measured).
            } catch DAVError.notFound {
                // Gone or arrived earlier, when there was no ETag to send.
            }
            if let server = try await copyIfAny(source) {
                do {
                    try await client.move(source, to: destination, ifMatch: server.etag)
                    return try await adopt(server, for: payload)
                } catch DAVError.preconditionFailed {
                    // A server that moves by copying was stopped in between: the card is in both places,
                    // and a card too many is better than one too few.
                    if try await copyIfAny(destination) != nil { return }
                    await conflicts.record(
                        .init(
                            operationId: write.operationId, addressBookId: payload.addressBookId,
                            contactId: payload.contactId, outcome: .gaveUp, at: now()))
                    throw DAVError.preconditionFailed
                }
            }
        }
        if try await copyIfAny(destination) != nil { return }
        for stop in (payload.via ?? []).reversed() {
            let url = client.resolve(href: stop)
            guard let server = try await copyIfAny(url) else { continue }
            try await client.move(url, to: destination, ifMatch: server.etag)
            return try await adopt(server, for: payload)
        }
        // Deleted on the server. An edit made since the move creates it again when it is sent.
        ContactsLog.contacts.notice("move \(write.operationId, privacy: .public): the card is gone, dropped")
        if let id = payload.contactId, let body = payload.before.body {
            try await store.deleteContact(id: id, holding: body)
        }
    }

    /// The server's newer card into the row, unless the user has edited it since. A sync has left it
    /// alone while the move was waiting, and does not ask for it again.
    private func adopt(_ server: (text: String, etag: String?), for payload: DAVWritePayload) async throws {
        guard let current = try await liveContact(payload), let id = current.id, let before = payload.before.body,
            let row = try? localRow(
                body: server.text, href: current.href, etag: server.etag, bookId: current.addressBookId,
                isFavorite: current.isFavorite)
        else { return }
        if try await store.settle(
            contactId: id, holding: before, with: row.record, emails: row.emails, phones: row.phones,
            memberUids: row.memberUids, search: row.search)
        {
            try await ContactAvatars.update(store: store, now: now(), new: row, previousVCard: before)
        }
    }

    private func copyIfAny(_ url: URL) async throws -> (text: String, etag: String?)? {
        do {
            return try await fetchServerCopy(url)
        } catch DAVError.notFound {
            // Its address book is gone.
            return nil
        }
    }

    // MARK: - Shares and the social setting

    /// The server skips a share it does not allow and answers 200 all the same (measured), so it is
    /// asked what it has now.
    private func settleShare(_ write: DAVWrite) async throws {
        let payload = write.payload
        guard let href = payload.href, let sharee = payload.sharee, let bookId = payload.addressBookId else { return }
        guard write.kind == .addressBookShare else {
            return try await store.settleAddressBookShare(principal: sharee, addressBookId: bookId, .removing)
        }
        let canWrite = payload.shareReadOnly == false
        let shares = try await client.shares(of: client.resolve(href: href))
        guard shares.contains(where: { $0.isWith(sharee) && $0.canWrite == canWrite }) else {
            throw ContactStop(reason: .refused)
        }
        try await store.settleAddressBookShare(
            principal: sharee, addressBookId: bookId, .saving, canWrite: canWrite)
    }

    private func setSocialPictures(_ isOn: Bool?, loginId: Int64) async throws {
        try await store.setPreference(
            key: ContactWriter.socialPicturesKey, value: isOn.map { $0 ? "yes" : "no" }, loginId: loginId,
            fetchedAt: Int64(now().timeIntervalSince1970))
    }

    // MARK: - Helpers

    static let vcardType = "text/vcard; charset=utf-8"

    /// The server's current text and ETag for one card, by a one-href multiget on its
    /// collection; nil when it is gone.
    private func fetchServerCopy(_ url: URL) async throws -> (text: String, etag: String?)? {
        let collection = url.deletingLastPathComponent()
        let href = url.path(percentEncoded: true)
        let resources = try await client.addressbookMultiget(collection, hrefs: [href])
        guard let resource = resources.first(where: { $0.addressData != nil }), let text = resource.addressData else {
            return nil
        }
        return (text, resource.etag)
    }

    /// The card's row, wherever it is by now.
    private func liveContact(_ payload: DAVWritePayload) async throws -> ContactRecord? {
        if let id = payload.contactId, let row = try await store.contact(id: id) { return row }
        guard let bookId = payload.addressBookId, let href = payload.href else { return nil }
        if let row = try await store.contact(addressBookId: bookId, href: href) { return row }
        // A write that creates a card cannot name its row. One queued after it does.
        guard !payload.before.existed, let name = href.split(separator: "/").last else { return nil }
        for row in try await store.pendingOperations(loginId: payload.loginId, mentioning: [String(name)]) {
            let later = OperationPayload.decode(row.payloadJSON).dav
            if later?.href == href, let id = later?.contactId, let row = try await store.contact(id: id) { return row }
        }
        return nil
    }

    private func localRow(
        body: String, href: String, etag: String?, bookId: Int64, isFavorite: Bool
    ) throws -> ContactRow {
        guard
            let row = ContactMapping.row(
                vcard: body, href: href, etag: etag, addressBookId: bookId,
                syncedAt: Int64(now().timeIntervalSince1970), isFavorite: isFavorite)
        else { throw DAVError.invalidResponse("vCard does not parse") }
        return row
    }

    private func writeLocal(
        body: String, href: String, etag: String?, bookId: Int64, previous: ContactRecord?, isFavorite: Bool? = nil
    ) async throws {
        let row = try localRow(
            body: body, href: href, etag: etag, bookId: bookId,
            isFavorite: isFavorite ?? previous?.isFavorite ?? false)
        try await store.upsert(
            contact: row.record, emails: row.emails, phones: row.phones, memberUids: row.memberUids, search: row.search)
        try await ContactAvatars.update(store: store, now: now(), new: row, previousVCard: previous?.vcard)
    }

    private func updateBook(_ payload: DAVWritePayload, displayName: String?, enabled: Bool?) async throws {
        var books = try await store.addressBooks(loginId: payload.loginId)
        let url = payload.href.map { collectionURLString(client.resolve(href: $0)) }
        guard let index = books.firstIndex(where: { $0.id == payload.addressBookId || $0.url == url }),
            let id = books[index].id
        else { return }
        if let displayName {
            books[index].displayName = displayName
            try await store.syncAddressBooks(books, loginId: payload.loginId)
        }
        if let enabled {
            try await store.setAddressBookEnabled(enabled, addressBookId: id)
        }
    }
}
