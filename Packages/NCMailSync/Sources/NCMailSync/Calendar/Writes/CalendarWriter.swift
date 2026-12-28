// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailCore
public import NCMailStore

/// Every change to calendars, events and tasks. `queue.calendar` is the only way in, for the
/// event editor, the invitation card, the grid's drags and calendar management alike.
///
/// Each call changes the mirror and queues the request in one transaction, so views update
/// through what they observe, offline as well. None of them waits for the network. They throw
/// ``CalendarWriteError`` when nothing was queued.
///
/// **An editor** opens `ICalendar.component(at:)` of a stored object, and hands the result of
/// `ICalendar.changing(_:to:scope:)` or `deleting(_:scope:)` to ``save(_:to:)`` together with the
/// row it opened. The row matters: it is what the user saw, and what a merge starts from. Edits
/// made before the first one was sent become one request, so attendees get one email.
///
/// **An invitation card** calls ``answer(_:as:comment:addresses:in:)`` with the object from the
/// mail. If a calendar has the event already, the answer goes there.
///
/// **Conflicts** come from ``CalendarConflict/all(in:)`` over
/// `store.observePendingOperations(loginId:)`, and end with ``resolve(_:loginId:keeping:)``.
public struct CalendarWriter: Sendable {
    let queue: MutationQueue
    var store: MailStore { queue.store }

    // MARK: - Events and tasks

    /// Adds an event or task and answers with its href.
    ///
    /// - Parameter replacingSameUID: an import. A second one of the same event updates the first.
    @discardableResult
    public func create(
        _ object: ICalendar, in calendarId: Int64, replacingSameUID: Bool = false
    ) async throws -> String {
        var object = object
        // Sabre refuses an object with a METHOD: that is for mail (415, measured).
        object.root.removeProperties("METHOD")
        let calendar = try await writableCalendar(calendarId, for: object)
        if replacingSameUID, let uid = CalendarParts(object).keys.first?.uid,
            let existing = try await store.calendarObjects(uid: uid, loginId: calendar.loginId)
                .first(where: { $0.calendarId == calendarId })
        {
            try await change(existing, to: object.text, object: object)
            return existing.href
        }
        let href = try newHref(in: calendar)
        try await add(object, to: calendar, at: href, kind: .calendarCreate)
        return href
    }

    /// Saves what `ICalendar.changing` or `ICalendar.deleting` made of `object`.
    ///
    /// The mirror may have received a newer version since `object` was opened. What the user
    /// changed is then put onto that one, unless both changed the time:
    /// ``CalendarWriteError/changedSinceOpened``.
    public func save(_ edit: ICalEdit, to object: CalendarObjectRecord) async throws {
        switch edit {
        case .deleted:
            try await delete(object)
        case .updated(let edited):
            let (current, body) = try await onto(object, edited)
            guard let merged = try? ICalendar.parse(current.ics), !CalendarMerge.haveSameContent(body, merged) else {
                return
            }
            try await change(current, to: body.text, object: body)
        case .split(let original, let future):
            let (current, body) = try await onto(object, original)
            let calendar = try await writableCalendar(current.calendarId, for: body)
            let new = CalendarNewObject(
                calendarId: current.calendarId, href: try newHref(in: calendar), body: future.text)
            var payload = payload(for: current, in: calendar)
            payload.body = body.text
            payload.created = [new]
            let own = await store.calendarOwnAddresses(loginId: calendar.loginId)
            try await enqueue(
                .calendarSplit, payload,
                [
                    try upsert(future, body: new.body, href: new.href, etag: nil, calendarId: new.calendarId, own: own),
                    try upsert(
                        body, body: body.text, href: current.href, etag: current.etag, calendarId: current.calendarId,
                        own: own),
                ])
        }
    }

    /// Takes a split back: the series whole again, and the one with the later dates away, in one
    /// transaction.
    ///
    /// Throws ``CalendarWriteError/laterDatesChanged`` when somebody changed the later dates since, and
    /// changes nothing then. A change the mirror has not heard of stops the deletion when it is sent,
    /// and the user decides.
    ///
    /// - Parameters:
    ///   - whole: the series as it was before, onto `object`, which is what the split left of it.
    ///   - future: the later dates as the split made them.
    public func undoSplit(
        restoring whole: ICalendar, onto object: CalendarObjectRecord, removing future: CalendarObjectRecord
    ) async throws {
        var writes: [(OperationKind, DAVWritePayload, [CalendarEffect])] = []
        let (current, body) = try await onto(object, whole)
        if let there = try? ICalendar.parse(current.ics), !CalendarMerge.haveSameContent(body, there) {
            writes.append(try await changing(current, to: body.text, object: body))
        }
        let calendar = try await writableCalendar(future.calendarId)
        if let uid = future.uid {
            let held = try await store.calendarObjects(uid: uid, loginId: calendar.loginId)
            if let later = held.first(where: { $0.calendarId == future.calendarId }) {
                guard let theirs = try? ICalendar.parse(later.ics), let ours = try? ICalendar.parse(future.ics),
                    CalendarMerge.haveSameContent(theirs, ours)
                else { throw CalendarWriteError.laterDatesChanged }
                var payload = payload(for: later, in: calendar)
                payload.isOnlyIfUnchanged = true
                writes.append(
                    (.calendarDelete, payload, [.deleteObject(calendarId: later.calendarId, href: later.href)]))
            } else if !held.isEmpty {
                // Moved to another calendar.
                throw CalendarWriteError.laterDatesChanged
            }
        }
        guard !writes.isEmpty else { return }
        // The series before the deletion: stopping in between shows a meeting twice and never loses it.
        try await queue.enqueueCalendar(writes)
    }

    /// Deletes the event or task with every occurrence. The server moves it to its trash bin and
    /// tells the attendees.
    public func delete(_ object: CalendarObjectRecord) async throws {
        let current = try await current(object)
        let calendar = try await writableCalendar(current.calendarId)
        try await enqueue(
            .calendarDelete, payload(for: current, in: calendar),
            [.deleteObject(calendarId: current.calendarId, href: current.href)])
    }

    /// Moves an event or task to another calendar.
    ///
    /// Within one login the server moves it and nobody is told. To another login it is copied
    /// and then deleted, which would cancel it for its attendees, so an event that has any is
    /// refused: ``CalendarWriteError/hasAttendees``.
    public func move(_ object: CalendarObjectRecord, to calendarId: Int64) async throws {
        let current = try await current(object)
        guard current.calendarId != calendarId else { return }
        guard let body = try? ICalendar.parse(current.ics) else { throw CalendarWriteError.nothingToSave }
        let source = try await writableCalendar(current.calendarId)
        let target = try await writableCalendar(calendarId, for: body)
        var payload = payload(for: current, in: source)

        guard source.loginId == target.loginId else {
            guard body.root.components.allSatisfy({ $0.property("ATTENDEE") == nil }) else {
                throw CalendarWriteError.hasAttendees
            }
            let token = UUID().uuidString
            let href = try newHref(in: target)
            var copy = newPayload(for: current.ics, in: target, at: href)
            copy.transfer = CalendarTransfer(token: token, partnerLoginId: source.loginId)
            payload.transfer = CalendarTransfer(token: token, partnerLoginId: target.loginId)
            let own = await store.calendarOwnAddresses(loginId: target.loginId)
            // One transaction, so there is no moment with the event in neither place.
            try await queue.enqueueCalendar([
                (
                    .calendarCreate, copy,
                    [try upsert(body, body: current.ics, href: href, etag: nil, calendarId: calendarId, own: own)]
                ),
                (.calendarDelete, payload, [.deleteObject(calendarId: current.calendarId, href: current.href)]),
            ])
            return
        }

        // Back to where a waiting move took it from, it gets its old name back: then nothing has
        // to be sent, and the server refuses a second name for it in the same calendar.
        let waiting = try await queue.pendingDAVWrites(loginId: source.loginId).last {
            $0.payload.destinationHref == current.href && $0.payload.calendarId == calendarId
        }
        // Otherwise a new name: whatever is found there after a crash is then ours.
        let destination = try waiting?.payload.href ?? newHref(in: target)
        payload.destinationHref = destination
        payload.destinationCalendarId = calendarId
        try await enqueue(
            .calendarMove, payload,
            [
                .moveObject(
                    fromCalendarId: current.calendarId, fromHref: current.href, toCalendarId: calendarId,
                    toHref: destination)
            ])
    }

    // MARK: - Answering

    /// Answers the invitation in a message.
    ///
    /// The answer goes onto the event if any writable calendar has it, and only onto the dates
    /// the invitation is about. Otherwise the event is added to `calendarId`.
    ///
    /// - Parameters:
    ///   - invitation: the attached object, METHOD included.
    ///   - addresses: every address of the user, lowercased.
    ///   - date: answers only this date of a series. The series and its answer stay as they are.
    ///   - sendReply: whether to notify the organiser and include the comment.
    ///   - joining: the invitation includes a newly added guest, missing from older copies.
    public func answer(
        _ invitation: ICalendar, as partstat: ICalPartstat, comment: String? = nil, addresses: Set<String>,
        on date: ICalRecurrenceID? = nil, sendReply: Bool = true, joining: Bool = false, in calendarId: Int64
    ) async throws {
        guard let address = Self.attendee(on: invitation, among: addresses) else { throw CalendarWriteError.notInvited }
        let comment = sendReply ? Self.note(comment) : nil
        let answer = Answer(address: address, sendReply: sendReply, joining: joining)
        var invitation = invitation
        invitation.root.removeProperties("METHOD")
        let calendar = try await writableCalendar(calendarId, for: invitation)

        if let uid = CalendarParts(invitation).keys.first?.uid {
            for held in try await store.calendarObjects(uid: uid, loginId: calendar.loginId) {
                guard let holder = try await store.calendar(id: held.calendarId), holder.isWritable,
                    let event = try? ICalendar.parse(held.ics)
                else { continue }
                let (merged, keys) = CalendarAnswer.merge(invitation, into: event, guest: joining ? address : nil)
                let answered =
                    if let date {
                        try Self.answered(
                            CalendarAnswer.keepingAnswers(of: address, from: event, in: merged), partstat,
                            comment: comment, for: address, on: date)
                    } else {
                        CalendarAnswer.answer(merged, partstat, comment: comment, for: address, keys: keys)
                    }
                try await change(held, to: answered.text, object: answered, kind: .calendarAnswer, answer: answer)
                return
            }
        }
        let answered = try Self.answered(invitation, partstat, comment: comment, for: address, on: date)
        try await add(
            answered, to: calendar, at: try newHref(in: calendar), kind: .calendarAnswer, answer: answer)
    }

    /// Answers for an event of the calendar itself: every date of it, or only `date`.
    public func answer(
        _ object: CalendarObjectRecord, as partstat: ICalPartstat, comment: String? = nil, addresses: Set<String>,
        on date: ICalRecurrenceID? = nil
    ) async throws {
        let current = try await current(object)
        guard let event = try? ICalendar.parse(current.ics), let address = Self.attendee(on: event, among: addresses)
        else { throw CalendarWriteError.notInvited }
        let answered = try Self.answered(event, partstat, comment: Self.note(comment), for: address, on: date)
        try await change(
            current, to: answered.text, object: answered, kind: .calendarAnswer, answer: Answer(address: address))
    }

    private struct Answer {
        var address: String
        var sendReply = true
        var joining = false

        func apply(to payload: inout DAVWritePayload) {
            payload.attendee = address
            payload.scheduleReply = sendReply ? nil : false
            payload.joining = joining ? true : nil
        }
    }

    private static func answered(
        _ event: ICalendar, _ partstat: ICalPartstat, comment: String?, for address: String,
        on date: ICalRecurrenceID?
    ) throws -> ICalendar {
        guard let date else { return CalendarAnswer.answer(event, partstat, comment: comment, for: address) }
        guard let answered = CalendarAnswer.answer(event, partstat, comment: comment, for: address, on: date)
        else { throw CalendarWriteError.noSuchObject }
        return answered
    }

    private static func note(_ comment: String?) -> String? {
        let text = comment?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    private static func attendee(on calendar: ICalendar, among addresses: Set<String>) -> String? {
        let own = Set(addresses.map { $0.lowercased() })
        return calendar.events.lazy.flatMap(\.attendees).compactMap(\.email).first(where: own.contains)
    }

    // MARK: - Calendars

    /// Creates a calendar and answers with its row, which takes events at once. `components` is
    /// `VEVENT`, `VTODO` or both, and cannot be changed later.
    @discardableResult
    public func createCalendar(
        _ properties: CalendarChange, components: [String] = ["VEVENT"], loginId: Int64
    ) async throws -> CalendarRecord {
        try await addCalendar(properties, loginId: loginId) { row, payload in
            row.supportsEvents = components.contains("VEVENT")
            row.supportsTasks = components.contains("VTODO")
            payload.components = components
        }
    }

    /// Subscribes to a feed. Its events arrive once the server has fetched it.
    @discardableResult
    public func subscribe(
        to source: URL, _ properties: CalendarChange, loginId: Int64
    ) async throws -> CalendarRecord {
        try await addCalendar(properties, loginId: loginId) { row, payload in
            row.isWritable = false
            row.sourceURL = source.absoluteString
            payload.sourceURL = source.absoluteString
        }
    }

    /// Changes a calendar's properties. For a calendar somebody shared, they are the login's own.
    public func update(calendarId: Int64, _ change: CalendarChange) async throws {
        try await update([(calendarId, change)])
    }

    /// Numbers the calendars in this order, and sends those whose place changed.
    public func reorder(calendarIds: [Int64]) async throws {
        var changes: [(Int64, CalendarChange)] = []
        for (order, id) in calendarIds.enumerated() where try await calendar(id).position != order {
            changes.append((id, CalendarChange(order: order)))
        }
        try await update(changes)
    }

    /// Deletes one of the login's own calendars, for everybody it is shared with.
    ///
    /// - Parameter undoFor: how long the request waits in the queue. The calendar is out of sight at
    ///   once, and ``undoDeletion(ofCalendar:)`` brings it back without the server having heard of it.
    public func deleteCalendar(_ calendarId: Int64, undoFor seconds: Int64 = 0) async throws {
        let calendar = try await calendar(calendarId)
        try await queue.enqueueCalendar(
            [
                (
                    .calendarCollectionDelete, try payload(for: calendar),
                    [.setCalendarRemoved(calendarId: calendarId, true)]
                )
            ], notBefore: seconds > 0 ? queue.configuration.now() + seconds : nil)
    }

    /// Leaves a calendar somebody shared. For them nothing changes.
    public func leaveCalendar(_ calendarId: Int64, undoFor seconds: Int64 = 0) async throws {
        // The same request as deleting one's own: a share is an entry in the login's own home.
        try await deleteCalendar(calendarId, undoFor: seconds)
    }

    /// Brings back a calendar whose deletion was not sent yet, with everything in it. Throws
    /// ``CalendarWriteError/noSuchCalendar`` when it is too late.
    public func undoDeletion(ofCalendar calendarId: Int64) async throws {
        try await queue.undoDeletion(ofCalendar: calendarId)
    }

    // MARK: - Conflicts

    /// Ends a conflict. For two different times, `mine` or `theirs` is whose dates the event
    /// gets; the other details keep both sides' changes. For an event that was deleted on the
    /// server, `mine` creates it again. For a refused write, `mine` tries again and `theirs`
    /// gives up.
    public func resolve(
        _ conflictId: Int64, loginId: Int64, keeping choice: CalendarConflict.Choice
    ) async throws {
        try await queue.resolveCalendar(conflictId, loginId: loginId, keeping: choice)
    }

    // MARK: - Building

    private func calendar(_ id: Int64) async throws -> CalendarRecord {
        guard let calendar = try await store.calendar(id: id), !calendar.isRemoved else {
            throw CalendarWriteError.noSuchCalendar
        }
        return calendar
    }

    private func writableCalendar(_ id: Int64, for object: ICalendar? = nil) async throws -> CalendarRecord {
        let calendar = try await calendar(id)
        guard calendar.isWritable else { throw CalendarWriteError.readOnly }
        guard let object else { return calendar }
        guard let component = CalendarParts(object).keys.first?.component else {
            throw CalendarWriteError.nothingToSave
        }
        guard component == "VTODO" ? calendar.supportsTasks : calendar.supportsEvents else {
            throw CalendarWriteError.unsupportedComponent
        }
        return calendar
    }

    /// By its row, which a move keeps, so an editor opened before the move still finds it.
    private func current(_ object: CalendarObjectRecord) async throws -> CalendarObjectRecord {
        guard let current = try await store.calendarObject(id: object.id) else {
            throw CalendarWriteError.noSuchObject
        }
        return current
    }

    private func onto(
        _ opened: CalendarObjectRecord, _ edited: ICalendar
    ) async throws -> (CalendarObjectRecord, ICalendar) {
        let current = try await current(opened)
        guard current.ics != opened.ics else { return (current, edited) }
        guard let base = try? ICalendar.parse(opened.ics), let theirs = try? ICalendar.parse(current.ics),
            case .merged(let merged) = CalendarMerge.merge(mine: edited, onto: theirs, base: base)
        else { throw CalendarWriteError.changedSinceOpened }
        return (current, merged)
    }

    private func newHref(in calendar: CalendarRecord) throws -> String {
        try Self.path(of: calendar) + UUID().uuidString + ".ics"
    }

    /// Host-relative with a trailing slash, as a multistatus spells it.
    static func path(of calendar: CalendarRecord) throws -> String {
        guard let path = URL(string: calendar.url)?.path(percentEncoded: true), !path.isEmpty else {
            throw CalendarWriteError.noSuchCalendar
        }
        return path.hasSuffix("/") ? path : path + "/"
    }

    private func payload(for object: CalendarObjectRecord, in calendar: CalendarRecord) -> DAVWritePayload {
        DAVWritePayload(
            loginId: calendar.loginId, calendarId: calendar.id, collectionHref: try? Self.path(of: calendar),
            href: object.href, etag: object.etag,
            before: DAVWriteSnapshot(existed: true, body: object.ics, etag: object.etag))
    }

    private func newPayload(for body: String, in calendar: CalendarRecord, at href: String) -> DAVWritePayload {
        DAVWritePayload(
            loginId: calendar.loginId, calendarId: calendar.id, collectionHref: try? Self.path(of: calendar),
            href: href, body: body, before: DAVWriteSnapshot(existed: false))
    }

    private func payload(for calendar: CalendarRecord) throws -> DAVWritePayload {
        let path = try Self.path(of: calendar)
        var before = DAVWriteSnapshot()
        before.calendar = calendar
        return DAVWritePayload(
            loginId: calendar.loginId, calendarId: calendar.id, collectionHref: path, href: path, before: before)
    }

    private func upsert(
        _ object: ICalendar, body: String, href: String, etag: String?, calendarId: Int64, own: Set<String>
    ) throws -> CalendarEffect {
        guard
            let row = CalendarObjectWrite(calendar: object, ics: body, href: href, etag: etag, ownAddresses: own)
        else { throw CalendarWriteError.nothingToSave }
        return .upsertObject(row, calendarId: calendarId)
    }

    private func add(
        _ object: ICalendar, to calendar: CalendarRecord, at href: String, kind: OperationKind,
        answer: Answer? = nil
    ) async throws {
        guard let calendarId = calendar.id else { throw CalendarWriteError.noSuchCalendar }
        let body = object.text
        var payload = newPayload(for: body, in: calendar, at: href)
        answer?.apply(to: &payload)
        let own = await store.calendarOwnAddresses(loginId: calendar.loginId)
        try await enqueue(
            kind, payload, [try upsert(object, body: body, href: href, etag: nil, calendarId: calendarId, own: own)])
    }

    private func change(
        _ current: CalendarObjectRecord, to body: String, object: ICalendar, kind: OperationKind = .calendarUpdate,
        answer: Answer? = nil
    ) async throws {
        try await queue.enqueueCalendar([
            try await changing(current, to: body, object: object, kind: kind, answer: answer)
        ])
    }

    private func changing(
        _ current: CalendarObjectRecord, to body: String, object: ICalendar, kind: OperationKind = .calendarUpdate,
        answer: Answer? = nil
    ) async throws -> (OperationKind, DAVWritePayload, [CalendarEffect]) {
        let calendar = try await writableCalendar(current.calendarId, for: object)
        var payload = payload(for: current, in: calendar)
        payload.body = body
        answer?.apply(to: &payload)
        let own = await store.calendarOwnAddresses(loginId: calendar.loginId)
        return (
            kind, payload,
            [
                try upsert(
                    object, body: body, href: current.href, etag: current.etag, calendarId: current.calendarId,
                    own: own)
            ]
        )
    }

    func enqueue(
        _ kind: OperationKind, _ payload: DAVWritePayload, _ effects: [CalendarEffect]
    ) async throws {
        try await queue.enqueueCalendar([(kind, payload, effects)])
    }

    private func update(_ changes: [(Int64, CalendarChange)]) async throws {
        var writes: [(OperationKind, DAVWritePayload, [CalendarEffect])] = []
        for (id, change) in changes {
            let calendar = try await calendar(id)
            var payload = try payload(for: calendar)
            payload.calendarChange = change
            writes.append((.calendarCollectionUpdate, payload, [.upsertCalendar(change.applied(to: calendar))]))
        }
        guard !writes.isEmpty else { return }
        try await queue.enqueueCalendar(writes)
    }

    private func addCalendar(
        _ properties: CalendarChange, loginId: Int64,
        _ describe: (inout CalendarRecord, inout DAVWritePayload) -> Void
    ) async throws -> CalendarRecord {
        let siblings = try await store.calendars(loginId: loginId).filter { $0.delegatorURL == nil }
        var properties = properties
        properties.order = properties.order ?? (siblings.map(\.position).max() ?? -1) + 1
        properties.isEnabled = properties.isEnabled ?? true
        let url = try await home(loginId: loginId, siblings: siblings) + Self.slug(properties.name ?? "") + "/"

        var row = CalendarRecord(loginId: loginId, url: url, fetchedAt: queue.configuration.now())
        var payload = DAVWritePayload(loginId: loginId, before: DAVWriteSnapshot(existed: false))
        describe(&row, &payload)
        // First, because the queue row names the calendar by its local id. A crash in between
        // leaves an empty calendar that the next list pass removes.
        let calendar = try await store.upsert(calendar: properties.applied(to: row))
        let path = try Self.path(of: calendar)
        payload.calendarId = calendar.id
        payload.collectionHref = path
        payload.href = path
        payload.calendarChange = properties
        let kind: OperationKind = payload.sourceURL == nil ? .calendarCollectionCreate : .calendarSubscribe
        try await enqueue(kind, payload, [])
        return calendar
    }

    /// The login's calendar home, from a calendar in it.
    func home(loginId: Int64, siblings: [CalendarRecord]) async throws -> String {
        if let url = siblings.first.flatMap({ URL(string: $0.url) }) {
            let home = url.deletingLastPathComponent().absoluteString
            return home.hasSuffix("/") ? home : home + "/"
        }
        // The user deleted every calendar. The login name is the user id unless they sign in
        // with something else, and then the server refuses and the row says so.
        guard let login = try await store.logins().first(where: { $0.id == loginId }),
            let server = URL(string: login.serverURL)
        else { throw CalendarWriteError.noSuchCalendar }
        return server.appending(path: "remote.php/dav/calendars/\(login.loginName)/").absoluteString
    }

    /// A readable address like the web's, made unique because the server may hold a name we do
    /// not know: a calendar in the trash bin keeps its own.
    private static func slug(_ name: String) -> String {
        let readable = name.lowercased().unicodeScalars
            .map { ("a"..."z").contains($0) || ("0"..."9").contains($0) ? Character($0) : "-" }
        let parts = String(readable).split(separator: "-").prefix(6)
        return (parts.map(String.init) + [String(UUID().uuidString.prefix(8)).lowercased()]).joined(separator: "-")
    }
}

extension MutationQueue {
    /// Changes to calendars, events and tasks.
    public nonisolated var calendar: CalendarWriter { CalendarWriter(queue: self) }

    /// The rows and what they change in the mirror, in one transaction.
    ///
    /// - Parameter notBefore: unix seconds. The rows wait until then as they would for a backoff, so
    ///   they are sent also when the app was quit in between.
    func enqueueCalendar(
        _ writes: [(kind: OperationKind, payload: DAVWritePayload, effects: [CalendarEffect])],
        notBefore: Int64? = nil
    ) async throws {
        let now = configuration.now()
        try await store.enqueue(
            try writes.map {
                var row = try PendingOperationRecord.calendar($0.kind, $0.payload, now: now)
                row.nextAttemptAt = notBefore
                return row
            },
            applying: writes.map { LocalEffect(messageIds: [], rows: $0.effects.map(RowEffect.calendar)) })
        CalendarWriteLog.writes.info(
            "queued \(writes.count, privacy: .public) \(writes.first?.kind.rawValue ?? "?", privacy: .public)")
        await wake(logins: Set(writes.map(\.payload.loginId)))
    }
}

extension PendingOperationRecord {
    static func calendar(_ kind: OperationKind, _ payload: DAVWritePayload, now: Int64) throws -> Self {
        PendingOperationRecord(
            kind: kind.rawValue, loginId: payload.loginId, payloadJSON: try OperationPayload(dav: payload).encoded(),
            createdAt: now, baseSyncedAt: now)
    }
}
