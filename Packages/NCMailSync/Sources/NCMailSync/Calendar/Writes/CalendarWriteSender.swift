// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import NCMailCore
public import NCMailNet
public import NCMailStore
internal import OSLog

/// Sends one folded calendar write and answers with what it leaves in the mirror (ADR-0144).
///
/// Every step can be repeated. The app may quit between two requests, and an answer can get
/// lost after the server acted, so each step first accepts the state it would have left behind.
/// The ``CalendarJournal`` knows which steps that can be true of.
///
/// What a retry cannot fix throws a ``CalendarStop``, and the drainer parks the row.
public struct CalendarWriteSender: Sendable {
    private let store: MailStore
    private let client: DAVClient

    public init(store: MailStore, client: DAVClient) {
        self.store = store
        self.client = client
    }

    /// The server's copy of an object.
    struct Copy: Equatable {
        var text: String
        var etag: String?

        /// The server leaves out the carriage returns when an object is read back, and its ETag
        /// is that of the bytes with them (measured).
        func isText(_ other: String) -> Bool {
            text.utf8.lazy.filter { $0 != 0x0D }.elementsEqual(other.utf8.lazy.filter { $0 != 0x0D })
        }
    }

    /// What a write that succeeded changes here.
    struct Sent {
        var effects: [CalendarEffect] = []
        /// By href: what is there now, and the text the user's next edit was made on.
        var stored: [String: (copy: Copy, sent: String)] = [:]
        /// Objects the server keeps at another path than the one we chose.
        var renamed: [String: String] = [:]
    }

    func send(_ write: DAVWrite, journal: CalendarJournal) async throws -> Sent {
        do {
            switch write.kind {
            case .calendarDelete: return try await delete(write)
            case .calendarCollectionCreate, .calendarSubscribe: return try await createCalendar(write, journal)
            case .calendarCollectionUpdate: return try await updateCalendar(write, journal)
            case .calendarCollectionDelete: return try await deleteCalendar(write)
            case .calendarDefault: return try await chooseDefault(write)
            case .calendarBirthdays: return try await enableBirthdays(write, journal)
            default: return try await change(write, journal)
            }
        } catch let stop as CalendarStop where write.payload.isCleanup == true && stop.reason == .deleted {
            // Nothing is left to undo.
            return Sent()
        } catch let error as DAVError {
            throw Self.stop(for: error) ?? error
        }
    }

    /// The answers that stay the same however often one asks.
    private static func stop(for error: DAVError) -> CalendarStop? {
        switch error {
        case .forbidden, .notFound, .collectionConflict, .propertyUpdateFailed, .uidConflict:
            CalendarStop(reason: .refused)
        case .preconditionFailed:
            CalendarStop(reason: .changedAgain)
        // 423 and 429 pass with time.
        case .server(let status, _, _) where (400..<500).contains(status) && status != 423 && status != 429:
            CalendarStop(reason: .refused)
        case .server(507, _, _):
            CalendarStop(reason: .refused)
        case .unauthorized, .server, .transport, .invalidResponse:
            nil
        }
    }

    // MARK: - Objects

    private func change(_ write: DAVWrite, _ journal: CalendarJournal) async throws -> Sent {
        let payload = write.payload
        guard let href = payload.href, let calendarId = payload.calendarId else { throw DAVError.notFound }
        let own = await store.calendarOwnAddresses(loginId: payload.loginId)
        var sent = Sent()

        // The new series before the shortened one: stopping in between shows a meeting twice,
        // and never loses it.
        for object in payload.created ?? [] {
            let copy = try await create(object.href, body: object.body, journal)
            sent.settle(object.href, calendarId: object.calendarId, copy: copy, sent: object.body, own: own)
        }
        guard payload.before.existed else {
            guard let body = payload.body else { throw DAVError.notFound }
            // An answer folded into an import or recreated after a conflict is still an answer.
            if write.kind == .calendarAnswer || payload.attendee != nil {
                try await answer(
                    body, at: href, calendarId: calendarId, payload: payload, own: own, journal,
                    into: &sent)
            } else {
                let copy = try await create(href, body: body, journal)
                sent.settle(href, calendarId: calendarId, copy: copy, sent: body, own: own)
            }
            return sent
        }

        var current = href
        if let destination = payload.destinationHref {
            try await move(href, to: destination, journal)
            current = destination
        }
        if let body = payload.body {
            let copy = try await update(
                current, body: body, base: payload.before.body, etag: payload.etag, named: href,
                scheduleReply: payload.scheduleReply ?? true, journal)
            sent.settle(current, calendarId: payload.currentCalendarId ?? calendarId, copy: copy, sent: body, own: own)
        }
        return sent
    }

    /// PUT for a name nobody has. Something being there means an earlier attempt arrived,
    /// because the name is ours and random.
    private func create(
        _ href: String, body: String, scheduleReply: Bool = true, _ journal: CalendarJournal
    ) async throws -> Copy {
        do {
            let etag = try await journal.perform(.put(body, of: href)) {
                try await put(body, at: href, createOnly: true, scheduleReply: scheduleReply)
            }
            return await stored(body, etag: etag, at: href)
        } catch DAVError.preconditionFailed {
            guard let server = try await fetch(href) else { throw DAVError.preconditionFailed }
            let base = await journal.bodies(of: href).first ?? body
            return try await reconcile(
                body, onto: server, at: href, base: base, named: href, scheduleReply: scheduleReply, journal)
        } catch DAVError.uidConflict(let existing) {
            let server = try await fetch(existing)
            throw CalendarStop(
                reason: .duplicate, serverHref: existing, serverBody: server?.text, serverETag: server?.etag)
        }
    }

    /// - Parameter name: the href the row knows the object by, which a move leaves behind.
    private func update(
        _ href: String, body: String, base: String?, etag: String?, named name: String, scheduleReply: Bool,
        _ journal: CalendarJournal
    ) async throws -> Copy {
        // Without an ETag there is no way to tell what would be overwritten, or whether the
        // object still exists: ask first.
        if let etag {
            do {
                let new = try await journal.perform(.put(body, of: name)) {
                    try await put(body, at: href, ifMatch: etag, scheduleReply: scheduleReply)
                }
                return await stored(body, etag: new, at: href)
            } catch DAVError.preconditionFailed {
                CalendarWriteLog.writes.info("412, merging")
            }
        }
        guard let server = try await fetch(href) else { throw CalendarStop(reason: .deleted) }
        return try await reconcile(
            body, onto: server, at: href, base: base ?? body, named: name, scheduleReply: scheduleReply, journal)
    }

    /// Our changes onto the server's copy, and one PUT with its ETag.
    private func reconcile(
        _ body: String, onto server: Copy, at href: String, base: String, named name: String,
        scheduleReply: Bool, _ journal: CalendarJournal
    ) async throws -> Copy {
        guard let mine = try? ICalendar.parse(body), let theirs = try? ICalendar.parse(server.text),
            let before = try? ICalendar.parse(base)
        else { throw DAVError.invalidResponse("calendar object does not parse") }
        let sent = await journal.bodies(of: name).compactMap { try? ICalendar.parse($0) }
        let outcome: CalendarMerge.Outcome =
            await journal.payload.isCleanup == true
            ? .merged(CalendarMerge.undo(sent, on: theirs, original: mine))
            : CalendarMerge.merge(mine: mine, onto: theirs, base: before, sent: sent)
        guard case .merged(let merged) = outcome else {
            throw CalendarStop(reason: .time, serverBody: server.text, serverETag: server.etag)
        }
        // An earlier attempt arrived and only its answer was lost. Another PUT is another email.
        if CalendarMerge.haveSameContent(merged, theirs) { return server }
        let text = merged.text
        do {
            let etag = try await journal.perform(.put(body, of: name)) {
                try await put(text, at: href, ifMatch: server.etag, scheduleReply: scheduleReply)
            }
            return await stored(text, etag: etag, at: href)
        } catch DAVError.preconditionFailed {
            throw CalendarStop(reason: .changedAgain, serverBody: server.text, serverETag: server.etag)
        }
    }

    /// The answer to an invitation the mirror has no copy of.
    ///
    /// The server's own scheduling may have delivered the event already, under a name of its
    /// own. The PUT then answers 409 naming that copy, and the answer goes onto it (ADR-0093).
    private func answer(
        _ body: String, at href: String, calendarId: Int64, payload: DAVWritePayload, own: Set<String>,
        _ journal: CalendarJournal, into sent: inout Sent
    ) async throws {
        let existing: String
        let scheduleReply = payload.scheduleReply ?? true
        do {
            let copy = try await create(href, body: body, scheduleReply: scheduleReply, journal)
            sent.settle(href, calendarId: calendarId, copy: copy, sent: body, own: own)
            return
        } catch let stop as CalendarStop where stop.reason == .duplicate {
            guard let href = stop.serverHref else { throw stop }
            existing = href
        }

        CalendarWriteLog.writes.info("answer: the calendar has the event already, updating it")
        try Task.checkCancellation()
        let server = try await fetch(existing)
        var text = body
        var isThere = false
        if let server, let attendee = payload.attendee, let ours = try? ICalendar.parse(body),
            let theirs = try? ICalendar.parse(server.text)
        {
            let answered = CalendarAnswer.carry(
                from: ours, to: theirs, for: attendee, joining: payload.joining == true)
            text = answered.text
            isThere = CalendarMerge.haveSameContent(answered, theirs)
        }
        let copy: Copy
        if isThere, let server {
            // An earlier attempt arrived. Another one would tell the organiser again.
            copy = server
        } else {
            do {
                let etag = try await put(text, at: existing, ifMatch: server?.etag, scheduleReply: scheduleReply)
                copy = await stored(text, etag: etag, at: existing)
            } catch DAVError.uidConflict, DAVError.preconditionFailed {
                throw CalendarStop(
                    reason: .changedAgain, serverHref: existing, serverBody: server?.text, serverETag: server?.etag)
            }
        }
        // The mirror may have received the server's copy meanwhile; there must be one row.
        sent.effects += [
            .deleteObject(calendarId: calendarId, href: existing),
            .moveObject(fromCalendarId: calendarId, fromHref: href, toCalendarId: calendarId, toHref: existing),
        ]
        sent.settle(existing, calendarId: calendarId, copy: copy, sent: body, own: own)
        sent.renamed[href] = existing
    }

    private func move(_ href: String, to destination: String, _ journal: CalendarJournal) async throws {
        do {
            try await journal.perform(.move) {
                try await client.move(client.resolve(href: href), to: client.resolve(href: destination))
            }
        } catch DAVError.preconditionFailed {
            // The destination is taken. Its name is ours, so an earlier attempt arrived — unless
            // the object is still in its old place as well.
            guard try await fetch(href) == nil else { throw DAVError.preconditionFailed }
            try await journal.record(.move)
        } catch DAVError.notFound {
            guard try await fetch(destination) != nil else { throw CalendarStop(reason: .deleted) }
            try await journal.record(.move)
        }
    }

    private func delete(_ write: DAVWrite) async throws -> Sent {
        guard let href = write.payload.href else { throw DAVError.notFound }
        let url = client.resolve(href: href)
        let isGuarded = write.payload.isOnlyIfUnchanged == true
        do {
            // Without an ETag nothing would stop it, so it asks what is there first.
            if isGuarded, write.payload.etag == nil { throw DAVError.preconditionFailed }
            try await client.delete(url, ifMatch: write.payload.etag)
        } catch DAVError.notFound {
            return Sent()
        } catch DAVError.preconditionFailed {
            // Also the answer for an object that is gone (measured).
            guard let server = try await fetch(href) else { return Sent() }
            // The copy in the other login does not have what changed here since.
            if write.payload.transfer != nil || (isGuarded && !write.payload.isOurs(server.text)) {
                throw CalendarStop(reason: .changedAgain, serverBody: server.text, serverETag: server.etag)
            }
            // The user wants it gone; that somebody reworded it in between changes nothing.
            CalendarWriteLog.writes.notice("deleting a newer version than the one that was shown")
            do {
                try await client.delete(url, ifMatch: server.etag)
            } catch DAVError.notFound {
                return Sent()
            } catch DAVError.preconditionFailed {
                throw CalendarStop(reason: .changedAgain, serverBody: server.text, serverETag: server.etag)
            }
        }
        return Sent()
    }

    // MARK: - Calendars

    private func createCalendar(_ write: DAVWrite, _ journal: CalendarJournal) async throws -> Sent {
        guard let href = write.payload.href else { throw DAVError.notFound }
        let url = client.resolve(href: href)
        let wanted = write.payload.calendarChange ?? CalendarChange()
        let name = wanted.name ?? ""
        var change = wanted
        do {
            if let source = write.payload.sourceURL {
                guard let source = URL(string: source) else { throw CalendarStop(reason: .refused) }
                // Whether it is shown is dropped here by the server and set below (measured).
                try await journal.perform(.calendar(wanted)) {
                    try await client.subscribe(
                        url, name: name, color: wanted.color, source: source, order: wanted.order)
                }
            } else {
                try await journal.perform(.calendar(wanted)) {
                    try await client.createCalendar(
                        url, name: name, color: wanted.color, components: write.payload.components ?? ["VEVENT"],
                        order: wanted.order)
                }
                if change.isEnabled == true { change.isEnabled = nil }
            }
            (change.name, change.color, change.order) = (nil, nil, nil)
        } catch DAVError.collectionConflict(405, _) {
            // It exists: an earlier attempt arrived. Its properties may have changed since.
            try await journal.record(.calendar(wanted))
        }
        try Task.checkCancellation()
        try await set(change, on: url)
        return Sent()
    }

    private func updateCalendar(_ write: DAVWrite, _ journal: CalendarJournal) async throws -> Sent {
        guard let href = write.payload.href, var change = write.payload.calendarChange else { return Sent() }
        let url = client.resolve(href: href)
        do {
            if write.payload.isCleanup == true {
                // Without an ETag on a calendar, reading first is as close as it gets.
                let listed = try await client.calendarHome(url.deletingLastPathComponent()).calendars
                guard let current = listed.first(where: { $0.url.path() == url.path() }) else { return Sent() }
                let attempted = write.payload.progress?.calendarChanges ?? []
                change = change.undoing(attempted, on: CalendarChange(current))
                try await set(change, on: url)
            } else {
                try await journal.perform(.calendar(change)) { [change] in try await set(change, on: url) }
            }
        } catch DAVError.notFound {
            // Deleted elsewhere: the next list pass takes it away here.
        }
        return Sent()
    }

    private func set(_ change: CalendarChange, on url: URL) async throws {
        var set: [DAVProposedProperty] = []
        var remove: [DAVQualifiedName] = []
        if let name = change.name { set.append(.init(.displayname, name)) }
        if let color = change.color { set.append(.init(.calendarColor, color)) }
        if let order = change.order { set.append(.init(.calendarOrder, String(order))) }
        if let isEnabled = change.isEnabled { set.append(.calendarEnabled(isEnabled)) }
        if let isTransparent = change.isTransparent { set.append(.transparent(isTransparent)) }
        if let isMuted = change.isMuted { set.append(.muted(isMuted)) }
        for (name, reminder) in [
            (DAVQualifiedName.defaultAlarmPartDay, change.defaultAlarmPartDay),
            (.defaultAlarmFullDay, change.defaultAlarmFullDay),
        ] {
            switch reminder {
            case .seconds(let seconds): set.append(.init(name, String(seconds)))
            case .some(.none): remove.append(name)
            case nil: break
            }
        }
        guard !set.isEmpty || !remove.isEmpty else { return }
        try await client.proppatch(url, set: set, remove: remove)
    }

    private func deleteCalendar(_ write: DAVWrite) async throws -> Sent {
        guard let href = write.payload.href else { throw DAVError.notFound }
        do {
            try await client.delete(client.resolve(href: href))
        } catch DAVError.notFound {
            // Gone already.
        }
        return Sent(effects: write.payload.calendarId.map { [.deleteCalendar(calendarId: $0)] } ?? [])
    }

    /// The property is the principal's, and not the schedule inbox's as in RFC 6638 (read in
    /// `CustomPropertiesBackend`).
    private func chooseDefault(_ write: DAVWrite) async throws -> Sent {
        guard let id = write.payload.calendarId, let calendar = try await store.calendar(id: id),
            let path = URL(string: calendar.url)?.path(percentEncoded: true)
        else {
            // The calendar went away meanwhile, and the server has chosen another.
            return Sent()
        }
        try await client.proppatch(
            try await client.currentUserPrincipal(),
            set: [DAVProposedProperty(.scheduleDefaultCalendarURL, value: .hrefs([path]))])
        return Sent()
    }

    private func enableBirthdays(_ write: DAVWrite, _ journal: CalendarJournal) async throws -> Sent {
        guard let href = write.payload.href else { throw DAVError.notFound }
        let home = client.resolve(href: href).deletingLastPathComponent()
        // Written down like the creation of a calendar, so that a Discard takes it away again.
        try await journal.perform(.calendar(CalendarChange())) { try await client.enableBirthdayCalendar(in: home) }
        // What was changed about it while this waited is folded into it, and the request takes no
        // properties. Asking for a calendar that is on already does nothing, so all of it can be repeated.
        if let change = write.payload.calendarChange {
            try await journal.perform(.calendar(change)) { try await set(change, on: client.resolve(href: href)) }
        }
        return Sent()
    }

    // MARK: - Requests

    private func put(
        _ body: String, at href: String, ifMatch: String? = nil, createOnly: Bool = false, scheduleReply: Bool
    ) async throws -> String? {
        try await client.put(
            client.resolve(href: href), data: Data(body.utf8), contentType: "text/calendar; charset=utf-8",
            ifMatch: ifMatch, createOnly: createOnly, scheduleReply: scheduleReply)
    }

    /// The server's copy; nil when the object, or its calendar, is gone.
    private func fetch(_ href: String) async throws -> Copy? {
        let collection = client.resolve(href: href).deletingLastPathComponent()
        do {
            return try await client.calendarMultiget(collection, hrefs: [href])
                .first { $0.calendarData != nil }
                .flatMap { resource in resource.calendarData.map { Copy(text: $0, etag: resource.etag) } }
        } catch DAVError.notFound {
            return nil
        }
    }

    /// What the server has after a PUT. It sends no ETag when it changed the object itself,
    /// which scheduling does, so the text has to be read back then. That failing does not undo
    /// the write: no ETag makes the next sync read the object.
    private func stored(_ body: String, etag: String?, at href: String) async -> Copy {
        if let etag { return Copy(text: body, etag: etag) }
        return (try? await fetch(href)) ?? Copy(text: body, etag: nil)
    }
}

extension CalendarWriteSender.Sent {
    fileprivate mutating func settle(
        _ href: String, calendarId: Int64, copy: CalendarWriteSender.Copy, sent: String, own: Set<String>
    ) {
        stored[href] = (copy, sent)
        guard let row = CalendarObjectWrite(ics: copy.text, href: href, etag: copy.etag, ownAddresses: own) else {
            return
        }
        effects.append(.settleObject(row, calendarId: calendarId, sent: sent))
    }
}

extension CalendarObjectWrite {
    init?(ics: String, href: String, etag: String?, ownAddresses: Set<String>) {
        guard let calendar = try? ICalendar.parse(ics) else { return nil }
        self.init(calendar: calendar, ics: ics, href: href, etag: etag, ownAddresses: ownAddresses)
    }
}

extension DAVWritePayload {
    /// Whether this is the object as the write found it, or as an earlier step of the write left it.
    fileprivate func isOurs(_ text: String) -> Bool {
        guard let theirs = try? ICalendar.parse(text) else { return false }
        let sent = href.flatMap { progress?.bodies[$0] } ?? []
        return ([before.body].compactMap(\.self) + sent).contains {
            (try? ICalendar.parse($0)).map { CalendarMerge.haveSameContent($0, theirs) } ?? false
        }
    }
}

extension ICalendar {
    var text: String { String(decoding: serialize(), as: UTF8.self) }
}

extension MailStore {
    /// The login's own calendar-user addresses as the calendar sync last read them. Empty before
    /// its first pass: an object written until then does not know the user's own answer.
    func calendarOwnAddresses(loginId: Int64) async -> Set<String> {
        guard let text = try? await metaValue(forKey: Self.calendarOwnAddressesKey(loginId: loginId)),
            let addresses = try? JSONDecoder().decode([String].self, from: Data(text.utf8))
        else { return [] }
        return Set(addresses)
    }
}

/// Counts, kinds and row ids only: never a title, a time, an address or a path.
enum CalendarWriteLog {
    static let writes = Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar-writes")
}
