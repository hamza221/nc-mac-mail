// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import NCMailCore
internal import NCMailStore

/// What puts the mirror back when a calendar write is discarded, and what a decision about a
/// conflict makes of it.
struct CalendarReversal {
    let store: MailStore
    let now: Int64

    /// The effects of discarding `item`: exactly what was there before its oldest row.
    ///
    /// Something the write may already have created on the server is deleted there too, or the
    /// next sync would bring back what the user threw away.
    func undo(_ item: CollapsedOperation) async throws -> [CalendarEffect] {
        guard let dav = item.payload.dav, let calendarId = dav.calendarId, let href = dav.href else { return [] }
        let own = await store.calendarOwnAddresses(loginId: dav.loginId)
        let mayBeThere = item.mayHaveBeenSent && item.lastError != CalendarStop.refusedMarker
        var effects: [CalendarEffect] = []

        switch item.kind {
        case .calendarCollectionCreate, .calendarSubscribe:
            effects = [.deleteCalendar(calendarId: calendarId)]
            if mayBeThere { effects.append(try remove(href, .calendarCollectionDelete, dav)) }
        case .calendarCollectionUpdate:
            if let change = dav.calendarChange, let before = dav.before.calendar,
                let current = try await store.calendar(id: calendarId)
            {
                effects = [.upsertCalendar(change.reverted(on: current, to: before))]
            }
        case .calendarCollectionDelete:
            effects = [.setCalendarRemoved(calendarId: calendarId, false)]
        default:
            for object in dav.created ?? [] {
                effects.append(.deleteObject(calendarId: object.calendarId, href: object.href))
                if mayBeThere { effects.append(try remove(object.href, .calendarDelete, dav)) }
            }
            guard dav.before.existed else {
                effects.append(.deleteObject(calendarId: calendarId, href: href))
                if mayBeThere && item.kind != .calendarDelete {
                    effects.append(try remove(href, .calendarDelete, dav))
                }
                return effects
            }
            if let destination = dav.destinationHref, let destinationId = dav.destinationCalendarId {
                effects.append(
                    .moveObject(
                        fromCalendarId: destinationId, fromHref: destination, toCalendarId: calendarId, toHref: href))
            }
            if let body = dav.before.body,
                let row = CalendarObjectWrite(ics: body, href: href, etag: dav.before.etag, ownAddresses: own)
            {
                effects.append(.upsertObject(row, calendarId: calendarId))
            }
        }
        return effects
    }

    /// A deletion that expects nothing: a 404 is as good.
    private func remove(_ href: String, _ kind: OperationKind, _ dav: DAVWritePayload) throws -> CalendarEffect {
        let payload = DAVWritePayload(loginId: dav.loginId, href: href, before: DAVWriteSnapshot(existed: false))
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
        guard var dav = item.payload.dav, let href = dav.currentHref, let calendarId = dav.currentCalendarId else {
            return .discard
        }
        dav.conflict = nil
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
                effects.append(try remove(object.href, .calendarDelete, dav))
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
            if item.kind == .calendarDelete { dav.etag = stop.serverETag }
            return .send(item.kind, dav, [])
        case (.changedAgain, .theirs), (.deleted, .theirs), (.duplicate, .theirs):
            return try takeTheirs()

        case (.deleted, .mine):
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
                    mine: mine, onto: theirs, base: base, schedule: choice == .mine ? .mine : .theirs)
            else { return .discard }
            if CalendarMerge.haveSameContent(merged, theirs) { return try takeTheirs() }
            let body = merged.text
            dav.body = body
            dav.etag = stop.serverETag
            dav.before.body = server
            dav.before.etag = stop.serverETag
            let row = CalendarObjectWrite(ics: body, href: href, etag: stop.serverETag, ownAddresses: own)
            return .send(item.kind, dav, row.map { [.upsertObject($0, calendarId: calendarId)] } ?? [])
        }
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
        switch try await reversal.decide(item, stop, keeping: choice) {
        case .send(let kind, let dav, let effects):
            let row = CalendarEffect.rewriteOperation(
                id: item.id, kind: kind.rawValue, payloadJSON: try OperationPayload(dav: dav).encoded(), unpark: true)
            try await store.finish(
                ids: Array(item.absorbedIds.dropFirst()),
                applying: [LocalEffect(messageIds: [], rows: (effects + [row]).map(RowEffect.calendar))])
        case .done(let effects):
            try await store.finish(
                ids: item.finishedIds, applying: [LocalEffect(messageIds: [], rows: effects.map(RowEffect.calendar))])
        case .discard:
            try await discardCalendar(item, among: OperationCollapse.collapse(rows))
        }
        await refreshCalendars(of: [item])
        await wake(logins: [loginId])
    }

    func refreshCalendars(of items: [CollapsedOperation]) async {
        let ids = items.compactMap(\.payload.dav).flatMap { [$0.calendarId, $0.destinationCalendarId] }
        await configuration.refreshCalendars?(Set(ids.compactMap(\.self)))
    }

    /// Throws a calendar write away, with everything that was built on it: an edit of an event
    /// whose creation is discarded has nothing left to edit.
    func discardCalendar(_ item: CollapsedOperation, among work: [CollapsedOperation]) async throws {
        try await CalendarDiscard(store: store, now: configuration.now()).run(item, among: work)
    }
}

/// Shared by the drainer's Discard and by a conflict that ends in one.
struct CalendarDiscard {
    let store: MailStore
    let now: Int64

    @discardableResult
    func run(_ item: CollapsedOperation, among work: [CollapsedOperation]) async throws -> [CollapsedOperation] {
        let reversal = CalendarReversal(store: store, now: now)
        var doomed = [item]
        for later in work where later.kind.isCalendar && later.order > item.order {
            if doomed.contains(where: { later.mustFollow($0) }) { doomed.append(later) }
        }
        // The other half of a copy to another login.
        if let transfer = item.payload.dav?.transfer, !transfer.isCopied {
            let partner = OperationCollapse.collapse(
                try await store.pendingOperations(loginId: transfer.partnerLoginId))
            doomed += partner.filter { $0.payload.dav?.transfer?.token == transfer.token && !$0.isInFlight }
        }
        var effects: [CalendarEffect] = []
        for item in doomed.reversed() { effects += try await reversal.undo(item) }
        // A deleted calendar keeps the rows it had set aside: they wait again.
        try await store.finish(
            ids: doomed.flatMap(\.absorbedIds),
            applying: [LocalEffect(messageIds: [], rows: effects.map(RowEffect.calendar))])
        return doomed
    }
}
