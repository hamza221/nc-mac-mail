// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import NCMailCore
internal import NCMailStore

/// What puts the mirror back when a calendar write is discarded, and what a decision about a
/// conflict makes of it.
struct CalendarReversal {
    let store: MailStore
    let now: Int64

    /// The effects of discarding `item`: exactly what was there before its oldest row, or the
    /// server's version where a conflict brought one along.
    ///
    /// Each step that may have happened on the server is undone there by a row of its own. Without
    /// that the next sync would bring back what the user threw away.
    func undo(_ item: CollapsedOperation) async throws -> [CalendarEffect] {
        if item.kind == .calendarDefault, let dav = item.payload.dav {
            // Should an answer have been lost, the next sync brings back what the server has.
            return [.setDefaultCalendar(loginId: dav.loginId, calendarId: dav.before.calendar?.id)]
        }
        guard !item.isCleanup, let dav = item.payload.dav, let calendarId = dav.calendarId, let href = dav.href else {
            return []
        }
        let progress = item.progress
        var effects: [CalendarEffect] = []

        switch item.kind {
        case .calendarCollectionCreate, .calendarSubscribe, .calendarBirthdays:
            effects = [.deleteCalendar(calendarId: calendarId)]
            if progress.isCalendarSent { effects.append(try remove(href, .calendarCollectionDelete, dav)) }
        case .calendarCollectionUpdate:
            guard let change = dav.calendarChange, let before = dav.before.calendar,
                let current = try await store.calendar(id: calendarId)
            else { return [] }
            effects = [.upsertCalendar(change.reverted(on: current, to: before))]
            if progress.isCalendarSent {
                var payload = DAVWritePayload(
                    loginId: dav.loginId, calendarId: calendarId, collectionHref: dav.collectionHref, href: href)
                payload.calendarChange = change.original(in: before)
                payload.progress = CalendarProgress(calendarChanges: progress.calendarChanges)
                effects.append(try cleanup(.calendarCollectionUpdate, payload))
            }
        case .calendarCollectionDelete:
            effects = [.setCalendarRemoved(calendarId: calendarId, false)]
        default:
            for object in dav.created ?? [] {
                effects.append(.deleteObject(calendarId: object.calendarId, href: object.href))
                if progress.mayHaveSent(object.href) { effects.append(try remove(object.href, .calendarDelete, dav)) }
            }
            if dav.before.existed {
                effects += try await restore(dav, calendarId: calendarId, href: href, progress)
            } else {
                effects.append(.deleteObject(calendarId: calendarId, href: href))
                if progress.mayHaveSent(href) { effects.append(try remove(href, .calendarDelete, dav)) }
            }
        }
        return effects
    }

    private func restore(
        _ dav: DAVWritePayload, calendarId: Int64, href: String, _ progress: CalendarProgress
    ) async throws -> [CalendarEffect] {
        var effects: [CalendarEffect] = []
        if let destination = dav.destinationHref, let destinationId = dav.destinationCalendarId {
            effects.append(
                .moveObject(
                    fromCalendarId: destinationId, fromHref: destination, toCalendarId: calendarId, toHref: href))
        }
        let sent = progress.bodies[href]
        // While our own edit may be in the server's version, that is not what to go back to.
        let theirs = sent == nil && dav.conflict?.serverHref == nil ? dav.conflict : nil
        if let body = theirs?.serverBody ?? dav.before.body {
            let own = await store.calendarOwnAddresses(loginId: dav.loginId)
            let etag = theirs?.serverBody == nil ? dav.before.etag : theirs?.serverETag
            if let row = CalendarObjectWrite(ics: body, href: href, etag: etag, ownAddresses: own) {
                effects.append(.upsertObject(row, calendarId: calendarId))
            }
        }

        guard progress.isMoved || sent != nil else { return effects }
        // What was there before, and everything we sent: only where the server still has a value of
        // ours does it get the old one back, and nothing is written when it has none.
        var payload = DAVWritePayload(
            loginId: dav.loginId, calendarId: calendarId, collectionHref: dav.collectionHref, href: href,
            body: sent == nil ? nil : dav.before.body, scheduleReply: dav.scheduleReply,
            before: DAVWriteSnapshot(existed: true))
        if progress.isMoved, let destination = dav.destinationHref {
            payload.href = destination
            payload.calendarId = dav.destinationCalendarId
            payload.destinationHref = href
            payload.destinationCalendarId = calendarId
        }
        if let sent, let name = payload.href { payload.progress = CalendarProgress(bodies: [name: sent]) }
        effects.append(try cleanup(progress.isMoved ? .calendarMove : .calendarUpdate, payload))
        return effects
    }

    /// A deletion that expects nothing: a 404 is as good.
    private func remove(_ href: String, _ kind: OperationKind, _ dav: DAVWritePayload) throws -> CalendarEffect {
        try cleanup(
            kind, DAVWritePayload(loginId: dav.loginId, href: href, before: DAVWriteSnapshot(existed: false)))
    }

    private func cleanup(_ kind: OperationKind, _ payload: DAVWritePayload) throws -> CalendarEffect {
        var payload = payload
        payload.isCleanup = true
        return .insertOperation(try .calendar(kind, payload, now: now))
    }

    // MARK: - Decisions

    enum Decision {
        /// Send this instead.
        case send(OperationKind, DAVWritePayload, [CalendarEffect])
        /// Nothing is left to send.
        case done([CalendarEffect])
        case discard
    }

    func decide(
        _ item: CollapsedOperation, _ stop: CalendarStop, keeping choice: CalendarConflict.Choice
    ) async throws -> Decision {
        if item.kind == .calendarDefault, var dav = item.payload.dav {
            dav.conflict = nil
            return choice == .mine ? .send(item.kind, dav, []) : .discard
        }
        guard var dav = item.payload.dav, let href = dav.currentHref, let calendarId = dav.currentCalendarId else {
            return .discard
        }
        dav.conflict = nil
        let sent = (dav.href.flatMap { item.progress.bodies[$0] } ?? []).compactMap { try? ICalendar.parse($0) }
        let own = await store.calendarOwnAddresses(loginId: dav.loginId)
        func theirs(at href: String) -> CalendarEffect? {
            stop.serverBody
                .flatMap { CalendarObjectWrite(ics: $0, href: href, etag: stop.serverETag, ownAddresses: own) }
                .map { .upsertObject($0, calendarId: calendarId) }
        }
        /// The server's version instead of everything this write made.
        func takeTheirs() throws -> Decision {
            var effects: [CalendarEffect] = []
            for object in dav.created ?? [] {
                effects.append(.deleteObject(calendarId: object.calendarId, href: object.href))
                if item.progress.mayHaveSent(object.href) {
                    effects.append(try remove(object.href, .calendarDelete, dav))
                }
            }
            let kept = stop.serverHref ?? href
            if kept != href || stop.serverBody == nil {
                effects.append(.deleteObject(calendarId: calendarId, href: href))
            }
            if let copy = theirs(at: kept) { effects.append(copy) }
            return .done(effects)
        }

        switch (stop.reason, choice) {
        case (.refused, .theirs):
            return .discard
        case (.refused, .mine):
            return .send(item.kind, dav, [])

        case (.changedAgain, .mine):
            // The merge runs again on whatever the server has by now.
            if item.kind == .calendarDelete {
                dav.etag = stop.serverETag
                // The user has seen what it is now.
                dav.isOnlyIfUnchanged = nil
            }
            return .send(item.kind, dav, [])
        case (.changedAgain, .theirs), (.deleted, .theirs), (.duplicate, .theirs):
            return try takeTheirs()

        case (.deleted, .mine):
            dav.forgetSent()
            dav.body = dav.body ?? dav.before.body
            dav.href = href
            dav.calendarId = calendarId
            dav.destinationHref = nil
            dav.destinationCalendarId = nil
            dav.etag = nil
            dav.before = DAVWriteSnapshot(existed: false)
            return .send(.calendarCreate, dav, [])

        case (.duplicate, .mine):
            guard let kept = stop.serverHref else { return .send(item.kind, dav, []) }
            dav.forgetSent()
            dav.href = kept
            dav.etag = stop.serverETag
            dav.before = DAVWriteSnapshot(existed: true, body: stop.serverBody, etag: stop.serverETag)
            return .send(
                (dav.created?.isEmpty ?? true) ? .calendarUpdate : .calendarSplit, dav,
                [
                    .deleteObject(calendarId: calendarId, href: kept),
                    .moveObject(fromCalendarId: calendarId, fromHref: href, toCalendarId: calendarId, toHref: kept),
                ])

        case (.time, _):
            // Half of a split means nothing without the other: their dates undo it.
            if choice == .theirs, !(dav.created?.isEmpty ?? true) { return try takeTheirs() }
            guard let server = stop.serverBody, let theirs = try? ICalendar.parse(server),
                let mine = dav.body.flatMap({ try? ICalendar.parse($0) }),
                let base = dav.before.body.flatMap({ try? ICalendar.parse($0) }),
                case .merged(let merged) = CalendarMerge.merge(
                    mine: mine, onto: theirs, base: base, sent: sent, schedule: choice == .mine ? .mine : .theirs)
            else { return .discard }
            if CalendarMerge.haveSameContent(merged, theirs) { return try takeTheirs() }
            let body = merged.text
            // It starts on the server's copy now, and nothing of it has been sent.
            dav.forgetSent()
            dav.body = body
            dav.etag = stop.serverETag
            dav.before.body = server
            dav.before.etag = stop.serverETag
            let row = CalendarObjectWrite(ics: body, href: href, etag: stop.serverETag, ownAddresses: own)
            return .send(item.kind, dav, row.map { [.upsertObject($0, calendarId: calendarId)] } ?? [])
        }
    }
}

extension DAVWritePayload {
    fileprivate mutating func forgetSent() {
        if let href { progress?.bodies[href] = nil }
    }
}

extension MutationQueue {
    func resolveCalendar(
        _ conflictId: Int64, loginId: Int64, keeping choice: CalendarConflict.Choice
    ) async throws {
        let rows = try await store.pendingOperations(loginId: loginId)
        guard
            let item = OperationCollapse.collapse(rows).first(where: { $0.absorbedIds.contains(conflictId) }),
            item.isParked, let stop = item.payload.dav?.conflict
        else { throw CalendarWriteError.noSuchConflict }

        let reversal = CalendarReversal(store: store, now: configuration.now())
        let isDecided: Bool
        switch try await reversal.decide(item, stop, keeping: choice) {
        case .send(let kind, let dav, let effects):
            let row = CalendarEffect.rewriteOperation(
                id: item.id, kind: kind.rawValue, payloadJSON: try OperationPayload(dav: dav).encoded(), unpark: true)
            isDecided = try await store.finish(
                ids: Array(item.absorbedIds.dropFirst()),
                applying: [LocalEffect(messageIds: [], rows: (effects + [row]).map(RowEffect.calendar))],
                unclaimed: item.absorbedIds)
        case .done(let effects):
            isDecided = try await store.finish(
                ids: item.finishedIds, applying: [LocalEffect(messageIds: [], rows: effects.map(RowEffect.calendar))],
                unclaimed: item.absorbedIds)
        case .discard:
            isDecided = try await discardCalendar(item, among: OperationCollapse.collapse(rows))
        }
        // "Retry now" has sent it again meanwhile.
        guard isDecided else { throw CalendarWriteError.noSuchConflict }
        await refreshCalendars(of: [item])
        await wake(logins: [loginId])
    }

    func undoDeletion(ofCalendar calendarId: Int64) async throws {
        guard let loginId = try await store.calendar(id: calendarId)?.loginId else {
            throw CalendarWriteError.noSuchCalendar
        }
        let work = OperationCollapse.collapse(try await store.pendingOperations(loginId: loginId))
        guard
            let item = work.first(where: {
                $0.kind == .calendarCollectionDelete && $0.payload.dav?.calendarId == calendarId
            }), !item.isInFlight
        else { throw CalendarWriteError.noSuchCalendar }
        guard try await discardCalendar(item, among: work) else { throw CalendarWriteError.noSuchCalendar }
        await refreshCalendars(of: [item])
        await wake(logins: [loginId])
    }

    func refreshCalendars(of items: [CollapsedOperation]) async {
        let ids = items.compactMap(\.payload.dav).flatMap { [$0.calendarId, $0.destinationCalendarId] }
        await configuration.refreshCalendars?(Set(ids.compactMap(\.self)))
    }

    /// Throws a calendar write away, with everything that was built on it: an edit of an event
    /// whose creation is discarded has nothing left to edit.
    ///
    /// - Returns: false when it is too late, because a drainer has taken or sent one of them since
    ///   `work` was read. Nothing has changed then.
    @discardableResult
    func discardCalendar(_ item: CollapsedOperation, among work: [CollapsedOperation]) async throws -> Bool {
        try await CalendarDiscard(store: store, now: configuration.now()).run(item, among: work) != nil
    }
}

/// Shared by the drainer's Discard and by a conflict that ends in one.
struct CalendarDiscard {
    let store: MailStore
    let now: Int64

    /// - Parameter isSender: the caller is the drainer of these rows and is not sending them. A claim
    ///   it finds on one is left from a launch that ended, and does not count.
    /// - Returns: what was thrown away, or nil when a drainer has taken or sent some of it since `work`
    ///   was read. Nothing has changed then.
    func run(
        _ item: CollapsedOperation, among work: [CollapsedOperation], isSender: Bool = false
    ) async throws -> [CollapsedOperation]? {
        let reversal = CalendarReversal(store: store, now: now)
        var doomed = [item]
        for later in work where later.kind.isCalendar && !later.isCleanup && later.order > item.order {
            if doomed.contains(where: { later.mustFollow($0) }) { doomed.append(later) }
        }
        var unclaimed = isSender ? [] : doomed.flatMap(\.absorbedIds)
        // The other half of a copy to another login, which has a drainer of its own.
        if let transfer = item.payload.dav?.transfer, !transfer.isCopied {
            let partner = OperationCollapse.collapse(
                try await store.pendingOperations(loginId: transfer.partnerLoginId))
            let halves = partner.filter { $0.payload.dav?.transfer?.token == transfer.token && !$0.isInFlight }
            doomed += halves
            unclaimed += halves.flatMap(\.absorbedIds)
        }
        var effects: [CalendarEffect] = []
        for item in doomed.reversed() { effects += try await reversal.undo(item) }
        // A deleted calendar keeps the rows it had set aside: they wait again.
        let isDone = try await store.finish(
            ids: doomed.flatMap(\.absorbedIds),
            applying: [LocalEffect(messageIds: [], rows: effects.map(RowEffect.calendar))], unclaimed: unclaimed)
        return isDone ? doomed : nil
    }
}
