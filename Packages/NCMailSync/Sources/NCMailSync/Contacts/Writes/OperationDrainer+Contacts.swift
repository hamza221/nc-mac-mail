// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import NCMailNet
internal import NCMailStore

/// The contact and address book rows of a login's drainer: what makes one wait, what a success
/// leaves behind, what parks it, and how it is taken back.
extension OperationDrainer {
    /// Whether `item` cannot go yet: something about the same card is still waiting before it, or the
    /// book it goes into was not created, or it deletes a card whose copy has not arrived elsewhere.
    func isContactHeld(_ item: CollapsedOperation, behind earlier: ArraySlice<CollapsedOperation>) -> Bool {
        if item.kind == .contactDelete, item.payload.dav?.transfer?.isCopied == false { return true }
        return earlier.contains { item.mustWait(for: $0) }
    }

    /// Hands a contact row to its handler.
    ///
    /// - Returns: what the success changes about the rows that are still waiting.
    func sendDAV(_ item: CollapsedOperation) async throws -> [LocalEffect] {
        guard let write = DAVWrite(item) else { throw MailError.notFound }
        guard let handler = configuration.dav else {
            // Queued while a handler existed, drained without one: a wiring fault, not the
            // operation's. It retries with backoff and surfaces after five attempts.
            throw MailError.server(status: 503, message: nil)
        }
        do {
            try await handler.send(write)
        } catch let error as DAVError {
            throw ContactStop(error, for: item.kind) ?? Self.mailError(for: error)
        }
        return try await followUps(of: item)
    }

    /// The copy arrived, so the original may be deleted. And what was folded into one move leaves rows
    /// that name a stop in between.
    private func followUps(of item: CollapsedOperation) async throws -> [LocalEffect] {
        var rows = await releaseOriginal(of: item).map(RowEffect.calendar)
        if item.kind == .contactMove, let loginId, let dav = item.payload.dav, let destination = dav.destination {
            let stops = (dav.via ?? []) + [dav.href].compactMap(\.self)
            let names = stops.compactMap { $0.split(separator: "/").last.map(String.init) }
            let waiting = try await store.pendingOperations(loginId: loginId, mentioning: names).compactMap { row in
                row.id.flatMap { id in CollapsedOperation(row).map { (id, $0) } }
            }
            rows += try ContactDiscard.readdress(
                // Another card may be at the old address by now. It was created there.
                waiting.filter { id, waiting in
                    !item.absorbedIds.contains(id) && waiting.payload.dav?.contactId == dav.contactId
                        && waiting.payload.dav?.before.existed == true
                }, from: Set(stops), to: destination)
        }
        return rows.isEmpty ? [] : [LocalEffect(messageIds: [], rows: rows)]
    }

    /// Keeps the row, visible at once and never retried by itself. `retryAll` clears the wait and the
    /// reason; `discard` takes the change back.
    func park(_ item: CollapsedOperation, _ stop: ContactStop) async {
        try? await store.reschedule(
            ids: item.absorbedIds,
            attempts: max(item.attempts, configuration.visibleAfterAttempts),
            nextAttemptAt: parkedUntil,
            lastError: stop.reason.rawValue
        )
        OperationLog.queue.error(
            """
            operation \(item.id, privacy: .public) \(item.kind.rawValue, privacy: .public) parked: \
            \(stop.reason.rawValue, privacy: .public)
            """)
    }

    /// **Discard** of a contact's row.
    ///
    /// - Returns: false when the other login's drainer has taken its half in the meantime. Nothing has
    ///   changed then.
    @discardableResult
    func discardContact(_ item: CollapsedOperation, rows: [PendingOperationRecord]) async throws -> Bool {
        var discard = try await ContactDiscard(item, rows: rows, store: store, now: configuration.now())
        try await discard.restoreMerged(into: item, rows: rows, store: store, now: configuration.now())
        guard
            try await store.finish(
                ids: discard.ids, applying: [LocalEffect(messageIds: [], rows: discard.effects)],
                unclaimed: discard.unclaimed)
        else { return false }
        if let handler = configuration.dav {
            for write in discard.restored { await handler.revert(write) }
        }
        if let partner = discard.partner { await configuration.wakeLogin?(partner) }
        return true
    }
}

extension PendingOperationRecord {
    static func dav(_ kind: OperationKind, _ payload: DAVWritePayload, now: Int64) throws -> Self {
        try calendar(kind, payload, now: now)
    }
}
