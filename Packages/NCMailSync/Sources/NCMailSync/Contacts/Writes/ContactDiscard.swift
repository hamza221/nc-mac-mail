// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import NCMailStore

/// What has to happen for a contact write to be thrown away, with what was built on it.
///
/// An edit and a move do not depend on each other, so discarding one keeps the other: the edits of a
/// card whose move is discarded go to where it is again. Only a card that was to be created takes
/// everything queued for it along.
struct ContactDiscard {
    /// Rows to delete, in the transaction that applies `effects`.
    var ids: [Int64] = []
    var effects: [RowEffect] = []
    /// Writes whose ``DAVWritePayload/before`` the handler then puts back.
    var restored: [DAVWrite] = []
    /// Rows of another login, which has a drainer of its own. None may be on its way.
    var unclaimed: [Int64] = []
    /// The other login, when its rows were changed.
    var partner: Int64?

    /// - Parameter rows: the rows of the login `item` belongs to.
    init(_ item: CollapsedOperation, rows: [PendingOperationRecord], store: MailStore, now: Int64) async throws {
        ids = item.absorbedIds
        if let transfer = item.payload.dav?.transfer,
            try await undo(transfer, of: item, rows: rows, store: store, now: now)
        {
            return
        }
        guard let dav = item.payload.dav else { return }
        let cardRows = rows.compactMap { row in
            row.id.flatMap { id in item.absorbedIds.contains(id) ? nil : CollapsedOperation(row).map { (id, $0) } }
        }

        switch item.kind {
        case .contactPut where !dav.before.existed:
            let chain = Self.chain(of: item, among: OperationCollapse.collapse(rows))
            ids = chain.flatMap(\.absorbedIds)
            restored = [Self.creation(of: chain, item)]
            effects = try Self.cleanup(chain, now: now)

        case .contactMove:
            guard let origin = dav.address, let id = dav.contactId, let bookId = origin.addressBookId else { return }
            effects = [.moveContact(id: id, addressBookId: bookId, href: origin.href, forgetsETag: false)]
            effects += try Self.readdress(
                cardRows, from: Set([dav.destinationHref].compactMap(\.self) + (dav.via ?? [])), to: origin)
            restored = [DAVWrite(operationId: item.id, kind: item.kind, payload: dav)]
            if item.mayHaveArrived, let oldest = item.absorbedIds.first {
                // In place of the move, so that the card is back before anything that waits for it is sent.
                ids = Array(item.absorbedIds.dropFirst())
                effects.append(
                    .calendar(
                        .rewriteOperation(
                            id: oldest, kind: OperationKind.contactMove.rawValue,
                            payloadJSON: try OperationPayload(dav: Self.wayBack(dav)).encoded(), unpark: true)))
            }

        case .contactDelete:
            restored = [DAVWrite(operationId: item.id, kind: item.kind, payload: dav)]
            if item.mayHaveArrived, dav.via?.isEmpty == false {
                effects = [.calendar(.insertOperation(try .dav(.contactMove, Self.wayBack(dav), now: now)))]
            }

        default:
            restored = [DAVWrite(operationId: item.id, kind: item.kind, payload: dav)]
        }
    }

    /// Brings back the contacts that were merged into the one `item` is about, and those merged into them:
    /// without it they would be deleted for a card nobody saved.
    mutating func restoreMerged(
        into item: CollapsedOperation, rows: [PendingOperationRecord], store: MailStore, now: Int64
    ) async throws {
        let work = OperationCollapse.collapse(rows)
        var waiting = [item]
        while let next = waiting.popLast() {
            for deletion in work where deletion.waits(forMerge: next) && !ids.contains(deletion.id) {
                let discard = try await ContactDiscard(deletion, rows: rows, store: store, now: now)
                ids += discard.ids
                effects += discard.effects
                restored += discard.restored
                waiting.append(deletion)
            }
        }
    }

    /// Takes a move to another login back, from whichever side it is asked. The card is where it was,
    /// as it was when it was moved; an edit from before the move still waits to be sent.
    ///
    /// - Returns: false when the copy has arrived already, or the original is gone: then nothing ties
    ///   the two together any more.
    private mutating func undo(
        _ transfer: CalendarTransfer, of item: CollapsedOperation, rows: [PendingOperationRecord],
        store: MailStore, now: Int64
    ) async throws -> Bool {
        let partnerRows = try await store.pendingOperations(loginId: transfer.partnerLoginId)
        func half(_ kind: OperationKind, in rows: [PendingOperationRecord]) -> CollapsedOperation? {
            rows.lazy.compactMap(CollapsedOperation.init).first {
                $0.kind == kind && $0.payload.dav?.transfer?.token == transfer.token
            }
        }
        let isOriginalHere = half(.contactDelete, in: rows) != nil
        guard let original = half(.contactDelete, in: isOriginalHere ? rows : partnerRows),
            let dav = original.payload.dav, let origin = dav.address, dav.transfer?.isCopied == false
        else { return false }

        let copyRows = isOriginalHere ? partnerRows : rows
        let work = OperationCollapse.collapse(copyRows)
        let chain =
            half(.contactPut, in: copyRows)
            .flatMap { copy in work.first { $0.absorbedIds.contains(copy.id) } }
            .map { Self.chain(of: $0, among: work) } ?? []
        ids = original.absorbedIds + chain.flatMap(\.absorbedIds)
        unclaimed = isOriginalHere ? chain.flatMap(\.absorbedIds) : original.absorbedIds
        if let id = dav.contactId, let bookId = origin.addressBookId {
            effects = [.moveContact(id: id, addressBookId: bookId, href: origin.href, forgetsETag: false)]
        }
        effects += try Self.cleanup(chain, now: now)
        restored = [DAVWrite(operationId: original.id, kind: .contactDelete, payload: dav)]
        partner = transfer.partnerLoginId
        return true
    }

    /// The item and everything later about the same card.
    private static func chain(
        of item: CollapsedOperation, among work: [CollapsedOperation]
    ) -> [CollapsedOperation] {
        var chain = [item]
        for later in work where later.kind.isContactCard && !later.isCleanup && !chain.contains(later) {
            guard (later.order, later.id) > (item.order, item.id) else { continue }
            if chain.contains(where: { later.mustWait(for: $0) }) { chain.append(later) }
        }
        return chain
    }

    /// The creation, with the address the card has reached since.
    private static func creation(of chain: [CollapsedOperation], _ item: CollapsedOperation) -> DAVWrite {
        var dav = item.payload.dav ?? DAVWritePayload(loginId: 0)
        if let moved = chain.last(where: { $0.kind == .contactMove })?.payload.dav?.destination { dav.address = moved }
        return DAVWrite(operationId: item.id, kind: item.kind, payload: dav)
    }

    /// Deletes on the server what an unanswered creation may have left there.
    private static func cleanup(_ chain: [CollapsedOperation], now: Int64) throws -> [RowEffect] {
        guard let first = chain.first, first.mayHaveArrived, let dav = first.payload.dav, let href = dav.href else {
            return []
        }
        var payload = DAVWritePayload(
            loginId: dav.loginId, addressBookId: dav.addressBookId, href: href,
            before: DAVWriteSnapshot(existed: false))
        payload.via = chain.flatMap(\.hrefs).filter { $0 != href }.sorted()
        payload.isCleanup = true
        return [.calendar(.insertOperation(try .dav(.contactDelete, payload, now: now)))]
    }

    /// A move that puts the card where it was, from wherever it is by now, and does nothing when it
    /// never left.
    private static func wayBack(_ dav: DAVWritePayload) -> DAVWritePayload {
        var payload = DAVWritePayload(
            loginId: dav.loginId, contactId: dav.contactId, etag: dav.etag, contactUID: dav.contactUID,
            before: dav.before)
        payload.address = dav.address
        payload.destination = dav.address
        payload.via = ((dav.via ?? []) + [dav.destinationHref].compactMap(\.self)).filter { $0 != dav.href }
        payload.isCleanup = true
        return payload
    }

    /// Gives waiting rows about a card at `old` its address `new`.
    static func readdress(
        _ rows: [(id: Int64, item: CollapsedOperation)], from old: Set<String>, to new: ContactAddress
    ) throws -> [RowEffect] {
        try rows.compactMap { id, item in
            guard item.kind.isContactCard, let href = item.payload.dav?.href, old.contains(href), href != new.href
            else { return nil }
            var payload = item.payload
            payload.dav?.address = new
            return .calendar(
                .rewriteOperation(
                    id: id, kind: item.kind.rawValue, payloadJSON: try payload.encoded(), unpark: false))
        }
    }
}
