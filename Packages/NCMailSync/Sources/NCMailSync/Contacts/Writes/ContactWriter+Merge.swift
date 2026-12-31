// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
public import NCMailCore
public import NCMailStore

extension ContactWriter {
    /// Writes `card` over `kept` and deletes `other`, which was merged into it.
    ///
    /// The deletion waits until the server has the merged card, and is taken back when that write is
    /// discarded: a refused merge leaves two contacts, never one with half of the data (ADR-0276). A
    /// favourite on either side is one afterwards.
    ///
    /// - Parameters:
    ///   - kept: as it was when `card` was made from it, and the same for `other`. When one of them has
    ///     changed since, this throws ``ContactWriteError/changed`` and nothing happens.
    public func merge(_ other: ContactRecord, into kept: ContactRecord, as card: VCard) async throws {
        guard let keptId = kept.id, let otherId = other.id, keptId != otherId,
            let target = try await store.contact(id: keptId), let source = try await store.contact(id: otherId)
        else { throw ContactWriteError.noSuchContact }
        guard target.vcard == kept.vcard, source.vcard == other.vcard else { throw ContactWriteError.changed }
        guard let targetBook = try await store.addressBook(id: target.addressBookId),
            let sourceBook = try await store.addressBook(id: source.addressBookId),
            targetBook.loginId == sourceBook.loginId
        else { throw ContactWriteError.noSuchAddressBook }
        guard !targetBook.isReadOnly, sourceBook.canRemoveCards else { throw ContactWriteError.readOnly }
        let arriving = try await queue.pendingDAVWrites(loginId: targetBook.loginId).contains { write in
            write.payload.transfer != nil && !write.hrefs.isDisjoint(with: [target.href, source.href])
        }
        guard !arriving else { throw ContactWriteError.stillArriving }

        var units = [
            try await queue.davUnit(
                .contactPut,
                ContactWriteHandler.putPayload(
                    loginId: targetBook.loginId, addressBookId: target.addressBookId, existing: target, card: card))
        ]
        if source.isFavorite, !target.isFavorite {
            units.append(
                try await queue.davUnit(
                    .contactFavorite,
                    ContactWriteHandler.favoritePayload(
                        loginId: targetBook.loginId, contact: target, favorite: true)))
        }
        var deletion = Self.payload(for: source, in: sourceBook)
        // What was merged. Only that may be deleted.
        deletion.body = source.vcard
        deletion.mergedInto = keptId
        units.append(try await queue.davUnit(.contactDelete, deletion))
        try await queue.enqueue(units)
    }
}
