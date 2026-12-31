// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import NCMailNet
internal import NCMailStore

/// The calendar rows of a login's drainer: what makes one wait, what a success leaves behind,
/// and what parks it.
extension OperationDrainer {
    /// Whether `item` cannot go yet: something about the same object, or the calendar it is in,
    /// is still waiting before it, or it deletes an event whose copy has not arrived elsewhere.
    func isHeld(_ item: CollapsedOperation, behind earlier: ArraySlice<CollapsedOperation>) -> Bool {
        guard item.kind.isCalendar else { return item.kind.isDAV && isContactHeld(item, behind: earlier) }
        if let transfer = item.payload.dav?.transfer, item.kind == .calendarDelete, !transfer.isCopied { return true }
        return earlier.contains { item.mustFollow($0) }
    }

    /// An event or a contact was on its way to a login that has been removed since, and its copy with
    /// it. The original stays where it is.
    func releaseAbandonedCopies(_ work: [CollapsedOperation]) async -> Bool {
        var released = false
        for item in work where item.kind == .calendarDelete || item.kind == .contactDelete {
            guard let transfer = item.payload.dav?.transfer, !transfer.isCopied,
                let logins = try? await store.logins(), !logins.contains(where: { $0.id == transfer.partnerLoginId })
            else { continue }
            guard item.kind.isCalendar else {
                let rows = (try? await store.pendingOperations(loginId: loginId ?? 0)) ?? []
                released = (try? await discardContact(item, rows: rows)) == true || released
                continue
            }
            released =
                (try? await CalendarDiscard(store: store, now: configuration.now())
                    .run(item, among: work, isSender: true)) != nil
                || released
        }
        return released
    }

    /// Sends a calendar row and settles it.
    ///
    /// - Returns: why it was parked, when it was.
    @discardableResult
    func sendCalendar(_ item: CollapsedOperation) async throws -> CalendarStop? {
        guard let sender = configuration.calendar else {
            // A wiring fault and not the operation's: it is retried, and seen after five.
            throw MailError.server(status: 503, message: nil)
        }
        guard let write = DAVWrite(item) else { throw MailError.notFound }
        // One row from here on, holding what is being sent. A row queued meanwhile can then be told
        // from what the server may have seen.
        if item.absorbedIds.count > 1 {
            try await store.finish(ids: Array(item.absorbedIds.dropFirst()), applying: [try Self.rewrite(item)])
        }
        let store = store
        let journal = CalendarJournal(write.payload) { payload in
            var changed = item
            changed.payload.dav = payload
            try await store.finish(ids: [], applying: [try Self.rewrite(changed)])
        }
        let sent: CalendarWriteSender.Sent
        do {
            sent = try await sender.send(write, journal: journal)
        } catch let stop as CalendarStop {
            var stopped = item
            stopped.payload.dav = await journal.payload
            await park(stopped, stop)
            return stop
        }
        var effects = sent.effects
        effects += await rebase(after: sent, finished: item.finishedIds)
        let copied = await releaseOriginal(of: item)
        effects += copied
        try await store.finish(
            ids: item.finishedIds,
            applying: [LocalEffect(messageIds: [], rows: effects.map(RowEffect.calendar))])
        if !copied.isEmpty, let partner = item.payload.dav?.transfer?.partnerLoginId {
            await configuration.wakeLogin?(partner)
        }
        if item.kind.isCalendarCollection { await configuration.refreshCalendars?([]) }
        return nil
    }

    /// The folded write in the oldest of its rows.
    private static func rewrite(_ item: CollapsedOperation) throws -> LocalEffect {
        LocalEffect(
            messageIds: [],
            rows: [
                .calendar(
                    .rewriteOperation(
                        id: item.id, kind: item.kind.rawValue, payloadJSON: try item.payload.encoded(), unpark: false))
            ])
    }

    /// Rows queued while this one was being sent were made on the old version. Giving them the
    /// new ETag spares each a 412. Where the server's text is not what we sent, they keep the old
    /// one: the 412 is what brings them its changes.
    private func rebase(after sent: CalendarWriteSender.Sent, finished: [Int64]) async -> [CalendarEffect] {
        // By file name: the path itself is escaped in the payload's JSON.
        let names = (Array(sent.stored.keys) + sent.renamed.keys).compactMap {
            $0.split(separator: "/").last.map(String.init)
        }
        guard let loginId, let rows = try? await store.pendingOperations(loginId: loginId, mentioning: names) else {
            return []
        }
        return rows.compactMap { row in
            guard let id = row.id, !finished.contains(id), let kind = OperationKind(rawValue: row.kind),
                kind.isCalendarObject
            else { return nil }
            var payload = OperationPayload.decode(row.payloadJSON)
            guard var dav = payload.dav, let href = dav.href else { return nil }
            let now = sent.renamed[href] ?? href
            guard let stored = sent.stored[now] else { return nil }
            dav.href = now
            if stored.copy.isText(stored.sent) {
                dav.etag = stored.copy.etag
                dav.before.etag = stored.copy.etag
            }
            guard dav != payload.dav else { return nil }
            payload.dav = dav
            guard let json = try? payload.encoded() else { return nil }
            return .rewriteOperation(id: id, kind: row.kind, payloadJSON: json, unpark: false)
        }
    }

    /// The copy arrived, so the original may be deleted.
    func releaseOriginal(of item: CollapsedOperation) async -> [CalendarEffect] {
        guard item.kind != .calendarDelete || item.sendsNothing, let transfer = item.payload.dav?.transfer,
            let rows = try? await store.pendingOperations(loginId: transfer.partnerLoginId)
        else { return [] }
        return rows.compactMap { row in
            var payload = OperationPayload.decode(row.payloadJSON)
            guard let id = row.id, payload.dav?.transfer?.token == transfer.token else { return nil }
            payload.dav?.transfer?.isCopied = true
            guard let json = try? payload.encoded() else { return nil }
            return .rewriteOperation(id: id, kind: row.kind, payloadJSON: json, unpark: false)
        }
    }

    /// Rows that cancel each other out: nothing to send, and still something to tell the other
    /// half of a copy.
    func finishWithoutSending(_ item: CollapsedOperation) async -> Bool {
        var effects = await releaseOriginal(of: item)
        if item.kind == .calendarCollectionDelete, let id = item.payload.dav?.calendarId {
            effects.append(.deleteCalendar(calendarId: id))
        }
        do {
            try await store.finish(
                ids: item.finishedIds,
                applying: [LocalEffect(messageIds: [], rows: effects.map(RowEffect.calendar))])
            return true
        } catch {
            OperationLog.queue.error("queue cleanup failed: \(describeOperation(error), privacy: .public)")
            return false
        }
    }

    /// Keeps the row until the user decides, with the server's version in it.
    private func park(_ item: CollapsedOperation, _ stop: CalendarStop) async {
        var parked = item
        parked.payload.dav?.conflict = stop
        do {
            try await store.finish(ids: Array(item.absorbedIds.dropFirst()), applying: [try Self.rewrite(parked)])
            try await store.reschedule(
                ids: [item.id], attempts: max(item.attempts, configuration.visibleAfterAttempts),
                nextAttemptAt: parkedUntil, lastError: stop.marker)
        } catch {
            OperationLog.queue.error("parking failed: \(describeOperation(error), privacy: .public)")
        }
        OperationLog.queue.error(
            """
            operation \(item.id, privacy: .public) \(item.kind.rawValue, privacy: .public) parked: \
            \(stop.reason.rawValue, privacy: .public)
            """
        )
    }

    /// How long the server wants to be left alone. It never says (ADR-0175); creating calendars
    /// is limited to ten an hour.
    static func patience(for kind: OperationKind) -> Duration {
        kind == .calendarCollectionCreate || kind == .calendarSubscribe ? .seconds(3600) : .seconds(60)
    }
}
