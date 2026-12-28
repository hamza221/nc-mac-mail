// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import Observation
import os

nonisolated let calendarLog = Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")

/// The calendar cards' state for one expanded message, driven by the mirror.
///
/// Reads: the body row (`schedulingJSON`, attachments, the text), the login's calendars, the event
/// in them by UID, the other messages about it, the queue's conflicts, the account's `imipCreate`,
/// the user's addresses, and the `itinerary` server result (ADR-0067). Writes: queued rows through
/// `CalendarActions`. Nothing here reads a network response; the one network-adjacent call is
/// `ServerResultFetcher.request`, which answers nothing.
@MainActor
@Observable
final class MessageCalendarModel {
    struct Context: Equatable {
        var messageId: Int64
        var remoteId: Int64
        var accountId: Int64
        var loginId: Int64
        var subject: String?
        var sentAt = Date.distantPast
    }

    private(set) var invitations: [CalendarInvitation] = []
    /// What each card says, by the invitation's id. One is missing until the calendars were read, so
    /// that no card shows buttons for a moment and then an answer.
    private(set) var readings: [CalendarInvitation.ID: InvitationReading] = [:]
    private(set) var itinerary: [ItineraryEntry] = []
    /// Calendar attachments offered for import — none when the message carries an iMIP
    /// object, whose card is the way to put that event in a calendar.
    private(set) var calendarAttachments: [AttachmentRecord] = []
    private(set) var calendars: [CalendarRecord] = []
    /// Whether ``calendars`` is the mirror's answer yet, rather than the empty start.
    private(set) var hasLoadedCalendars = false
    /// Who "me" is on an invitation: the login's account and alias addresses, and those its
    /// calendars know the user by. Lowercased.
    private(set) var addresses: Set<String> = []
    /// Who answers an invitation that lists none of `addresses`: the account the message
    /// arrived in (ADR-0123).
    private(set) var guest: MeetingAttendee?
    /// The account's "Automatically create tentative appointments in calendar" (WS-39).
    private(set) var imipCreate = false
    /// The date the text names, when the message carries no invitation.
    private(set) var foundDate: FoundDate?
    /// What the user has at ``busyTimes``, in that order. Nil until it is known.
    private(set) var clashes: [[CalendarClash]]?
    /// Answers to these invitations that the server did not take, by UID.
    private(set) var conflicts: [String: CalendarConflict] = [:]
    /// Itinerary UIDs and attachment ids imported this sitting, and where to.
    private(set) var imported: [String: String] = [:]
    private(set) var busy: Set<String> = []
    /// One sentence for the pane after a write, the web's toast.
    var notice: String?
    var failure: String?

    let services: MessageViewServices
    /// Where all-day events and times without a zone are placed.
    let timeZone: TimeZone
    let now: () -> Date
    private(set) var context: Context?
    /// What the calendars and the other messages have for each UID.
    @ObservationIgnored private var copies: [String: [InvitationReading.Copy]] = [:]
    @ObservationIgnored private var mails: [String: [InvitationReading.Mail]] = [:]

    init(
        services: MessageViewServices, timeZone: TimeZone = .current, now: @escaping () -> Date = { .now }
    ) {
        self.services = services
        self.timeZone = timeZone
        self.now = now
    }

    var actions: CalendarActions? {
        context.map { CalendarActions(loginId: $0.loginId, queue: services.queue) }
    }

    var eventCalendars: [CalendarRecord] { CalendarObjects.eventCalendars(calendars) }
    var taskCalendars: [CalendarRecord] { CalendarObjects.taskCalendars(calendars) }

    private func read() {
        var new: [CalendarInvitation.ID: InvitationReading] = [:]
        for invitation in invitations {
            // Without a UID nothing can be looked up, and the message speaks for itself.
            guard let copies = invitation.uid.map({ copies[$0] }) ?? [] else { continue }
            new[invitation.id] = InvitationReading(
                invitation, copies: copies, mails: invitation.uid.flatMap { mails[$0] } ?? [], addresses: addresses,
                guest: guest, now: now(), timeZone: timeZone)
        }
        if readings != new { readings = new }
    }

    // MARK: - What the message is about

    /// The invitation the agenda panel and the overlaps are about. A message has one (ADR-0180).
    private var subject: (invitation: CalendarInvitation, reading: InvitationReading)? {
        guard let first = invitations.first, let reading = readings[first.id] else { return nil }
        return (first, reading)
    }

    /// Where the panel goes: the invitation's next date, or the date in the text.
    var day: Date? { invitations.isEmpty ? foundDate?.start : subject?.reading.dates.first?.start }

    /// The time of ``day``, when there is one.
    var time: DateInterval? {
        if invitations.isEmpty { return foundDate.flatMap { $0.hasTime ? $0.interval : nil } }
        return subject?.reading.dates.first.flatMap { $0.isAllDay ? nil : $0.interval }
    }

    /// The invitation to draw among the day's events: unanswered, and in no calendar at this time.
    var proposal: CalendarGridItem? {
        guard let (invitation, reading) = subject, reading.state == .invited || reading.state == .uninvited,
            reading.isMissingFromCalendar,
            let date = reading.dates.first
        else { return nil }
        let target = CalendarObjects.preferred(eventCalendars).flatMap(CalendarInfo.init)
        return CalendarGridItem(
            id: "invitation/\(invitation.uid ?? invitation.id)", title: reading.event.summary ?? "", start: date.start,
            end: date.end, isAllDay: date.isAllDay, color: target?.color ?? NCUsernameColor.rgb(for: ""),
            answer: .proposed, hasAttendees: !reading.event.attendees.isEmpty, location: reading.event.location)
    }

    /// The times to compare with the calendars: what the user is asked for, or might make an event
    /// of. Nothing that is over.
    var busyTimes: [DateInterval] {
        if invitations.isEmpty {
            return foundDate.flatMap { $0.interval.end > now() ? [$0.interval] : nil } ?? []
        }
        guard let reading = subject?.reading else { return [] }
        switch reading.state {
        case .invited, .uninvited, .answered: return reading.dates.map(\.interval).filter { $0.end > now() }
        default: return []
        }
    }

    var busyUID: String? { invitations.first?.uid }

    func set(clashes new: [[CalendarClash]]?) {
        if clashes != new { clashes = new }
    }

    /// Tells the panel what the message is about. The rules about picked days and other messages are
    /// the panel's.
    ///
    /// - Parameter openMessage: the one the list has open, which another message of the thread may be
    ///   expanded in.
    func publish(to focus: AgendaFocus, openMessage: Int64) {
        focus.suggest(day: day.map { CivilDay($0, in: timeZone) }, time: time, for: openMessage)
        focus.propose(proposal, for: openMessage)
    }

    /// Why nothing can be answered or created, once the calendars are read.
    var missingEventCalendar: MissingEventCalendar? {
        hasLoadedCalendars ? CalendarObjects.missingEventCalendar(in: calendars) : nil
    }

    /// Where an invitation answer goes, as "More options" shows it.
    enum AnswerTarget: Equatable {
        /// `imipCreate` is on: the server put the event in the default calendar, and the
        /// answer has to update that copy.
        case serverCopy
        /// More than one calendar takes events: a picker.
        case choice([CalendarRecord])
        /// Exactly one: still named, so the user sees where the answer lands
        /// (nextcloud/mail#14577).
        case only(CalendarRecord)
        case none
    }

    var answerTarget: AnswerTarget {
        if imipCreate { return .serverCopy }
        let calendars = eventCalendars
        switch calendars.count {
        case 0: return .none
        case 1: return calendars.first.map(AnswerTarget.only) ?? .none
        default: return .choice(calendars)
        }
    }

    /// The calendar an answer is written into: the picked one, else the preferred one.
    func answerCalendar(selected: Int64?) -> CalendarRecord? {
        let calendars = eventCalendars
        if imipCreate { return CalendarObjects.preferred(calendars) }
        return calendars.first { $0.id == selected } ?? CalendarObjects.preferred(calendars)
    }

    // MARK: - Observation

    /// Observes everything for `context` until the calling task is cancelled — the view's
    /// `.task(id:)`, which is cancelled when the expanded message changes.
    func run(_ context: Context) async {
        reset(to: context)
        await loadAddresses(context)
        let (uids, continuation) = AsyncStream<Set<String>>.makeStream()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.observeBody(context, found: continuation) }
            group.addTask { await self.observeCalendars(context) }
            group.addTask { await self.observeItinerary(context) }
            group.addTask { await self.observeEvents(context, uids: uids) }
        }
    }

    private func reset(to context: Context) {
        self.context = context
        invitations = []
        readings = [:]
        itinerary = []
        calendarAttachments = []
        foundDate = nil
        clashes = nil
        conflicts = [:]
        copies = [:]
        mails = [:]
        addresses = []
        calendars = []
        imipCreate = false
        hasLoadedCalendars = false
        guest = nil
        imported = [:]
        busy = []
        notice = nil
        failure = nil
    }

    private func loadAddresses(_ context: Context) async {
        guard let account = try? await services.store.account(id: context.accountId) else { return }
        imipCreate = account.imipCreate
        guest = account.emailAddress.isEmpty ? nil : MeetingAttendee(name: account.name, email: account.emailAddress)
        addresses = await services.store.ownAddresses(account: account, loginId: context.loginId)
    }

    private func observeBody(_ context: Context, found: AsyncStream<Set<String>>.Continuation) async {
        defer { found.finish() }
        var body: MessageBodyRecord?
        do {
            for try await stored in services.store.observeBody(messageId: context.messageId) {
                guard self.context == context else { return }
                let read = CalendarInvitation.invitations(schedulingJSON: stored?.body.schedulingJSON)
                if read != invitations {
                    invitations = read
                    self.read()
                    found.yield(Set(read.compactMap(\.uid)))
                }
                let files = (stored?.attachments ?? []).filter(CalendarObjects.isCalendarAttachment)
                calendarAttachments = read.isEmpty ? files : []
                // The row is delivered again for every image that is stored under it.
                if stored?.body != body {
                    body = stored?.body
                    let date: FoundDate? =
                        if read.isEmpty, let body { await self.date(in: body, of: context) } else { nil }
                    guard self.context == context else { return }
                    if date != foundDate { foundDate = date }
                }
            }
        } catch {
            calendarLog.error("body observation stopped: \(RenderFailure.label(error), privacy: .public)")
        }
    }

    /// Off the main actor: the sender chose the text, and the detector is slow on some of them.
    private func date(in body: MessageBodyRecord, of context: Context) async -> FoundDate? {
        let finder = MessageDateFinder(sentAt: context.sentAt, now: now(), timeZone: timeZone)
        return await Task.detached(priority: .userInitiated) {
            finder.date(subject: context.subject, html: body.html, plain: body.plainBody)
        }.value
    }

    /// The events the message is about, wherever the login has them, and what else was mailed about
    /// them.
    private func observeEvents(_ context: Context, uids: AsyncStream<Set<String>>) async {
        var following: Task<Void, Never>?
        defer { following?.cancel() }
        for await uids in uids {
            following?.cancel()
            guard !uids.isEmpty else { continue }
            following = Task { [weak self] in
                await withTaskGroup(of: Void.self) { group in
                    for uid in uids {
                        group.addTask { await self?.observeCopies(uid, context) }
                        group.addTask { await self?.observeMails(uid, context) }
                    }
                    group.addTask { await self?.observeConflicts(uids, context) }
                }
            }
        }
    }

    private func observeCopies(_ uid: String, _ context: Context) async {
        do {
            for try await rows in services.store.observeCalendarObjects(uid: uid, loginId: context.loginId) {
                guard self.context == context, !Task.isCancelled else { return }
                let read = rows.compactMap { row in
                    (try? ICalendar.parse(row.ics)).map {
                        InvitationReading.Copy(objectId: row.id, calendarId: row.calendarId, calendar: $0)
                    }
                }
                guard copies[uid] != read else { continue }
                copies[uid] = read
                self.read()
            }
        } catch {
            calendarLog.error("event observation stopped: \(RenderFailure.label(error), privacy: .public)")
        }
    }

    private func observeMails(_ uid: String, _ context: Context) async {
        do {
            for try await rows in services.store.observeInvitationMessages(uid: uid, loginId: context.loginId) {
                guard self.context == context, !Task.isCancelled else { return }
                let read = rows.compactMap(InvitationReading.Mail.init)
                guard mails[uid] != read else { continue }
                mails[uid] = read
                self.read()
            }
        } catch {
            calendarLog.error("invitation observation stopped: \(RenderFailure.label(error), privacy: .public)")
        }
    }

    private func observeConflicts(_ uids: Set<String>, _ context: Context) async {
        do {
            for try await rows in services.store.observePendingOperations(loginId: context.loginId) {
                guard self.context == context, !Task.isCancelled else { return }
                var found: [String: CalendarConflict] = [:]
                for conflict in CalendarConflict.all(in: rows) {
                    let uid = (conflict.mine ?? conflict.theirs)?.events.first?.uid
                    if let uid, uids.contains(uid) { found[uid] = conflict }
                }
                if conflicts != found { conflicts = found }
            }
        } catch {
            calendarLog.error("queue observation stopped: \(RenderFailure.label(error), privacy: .public)")
        }
    }

    private func observeCalendars(_ context: Context) async {
        do {
            for try await rows in services.store.observeCalendars(loginId: context.loginId) {
                guard self.context == context else { return }
                calendars = rows
                hasLoadedCalendars = true
            }
        } catch {
            calendarLog.error("calendar observation stopped: \(RenderFailure.label(error), privacy: .public)")
        }
    }

    /// Asks for the message's itinerary once (the row is kept 30 days) and follows the row.
    private func observeItinerary(_ context: Context) async {
        let kind = ServerResultKind.itinerary
        let key = ServerResultKind.messageKey(context.messageId)
        await services.serverResults?.request(kind: kind, key: key)
        do {
            for try await row in services.store.observeServerResult(
                kind: kind.rawValue, key: key, loginId: context.loginId)
            {
                guard self.context == context else { return }
                guard let row, case .ready(let data)? = try? ServerResultPayload(payloadJSON: row.payloadJSON) else {
                    itinerary = []
                    continue
                }
                itinerary = ItineraryEntry.entries(in: data, remoteMessageId: context.remoteId)
            }
        } catch {
            calendarLog.error("itinerary observation stopped: \(RenderFailure.label(error), privacy: .public)")
        }
    }

    // MARK: - Writes

    /// The answer comes back as a change of the event in the mirror, which the card observes.
    ///
    /// - Parameter date: answers only this date of a series.
    func answer(
        _ invitation: CalendarInvitation, _ partstat: ICalPartstat, comment: String?, sendReply: Bool = true,
        on date: ICalRecurrenceID? = nil, in calendar: CalendarRecord?
    ) async {
        guard let uid = invitation.uid else { return }
        guard let actions, let calendar else {
            failure = String(localized: "There is no calendar to save your answer to.")
            return
        }
        await perform(key: uid) {
            try await actions.answer(
                self.readings[invitation.id]?.subject ?? invitation, partstat, comment: comment,
                addresses: self.addresses,
                guest: self.guest, sendReply: sendReply, on: date, in: calendar)
            self.notice =
                sendReply
                ? String(localized: "Your answer will be sent to the organizer.")
                : String(localized: "Your answer will be saved to your calendar.")
        }
    }

    func resolve(_ conflict: CalendarConflict, keeping choice: CalendarConflict.Choice, uid: String) async {
        guard let actions else { return }
        await perform(key: uid) { try await actions.resolve(conflict, keeping: choice) }
    }

    func importEntry(_ entry: ItineraryEntry, into calendar: CalendarRecord) async {
        guard let actions, let object = entry.calendar() else { return }
        await perform(key: entry.uid) {
            try await actions.put(object, into: calendar)
            self.imported[entry.uid] = calendar.displayName ?? ""
            self.notice = String(localized: "Event imported into \(calendar.displayName ?? "")")
        }
    }

    func importAttachment(_ attachment: AttachmentRecord, into calendar: CalendarRecord) async {
        guard let actions, let context else { return }
        await perform(key: attachment.attachmentId) {
            let data = try await self.bytes(of: attachment, messageId: context.messageId)
            try await actions.importFile(data, into: calendar)
            self.imported[attachment.attachmentId] = calendar.displayName ?? ""
            self.notice = String(localized: "Event imported into \(calendar.displayName ?? "")")
        }
    }

    func create(task: TaskDraft, in calendar: CalendarRecord) async -> Bool {
        guard let actions else { return false }
        return await perform(key: "task") {
            try await actions.put(task.calendar(zone: self.timeZone), into: calendar)
            self.notice = String(localized: "Task created")
        }
    }

    @discardableResult
    private func perform(key: String, _ write: () async throws -> Void) async -> Bool {
        busy.insert(key)
        defer { busy.remove(key) }
        failure = nil
        notice = nil
        do {
            try await write()
            return true
        } catch {
            calendarLog.error("calendar write failed: \(RenderFailure.label(error), privacy: .public)")
            failure = Self.sentence(for: error)
            return false
        }
    }

    static func sentence(for error: any Error) -> String {
        switch error {
        case CalendarActions.Failure.noQueue: String(localized: "Calendar changes need the account to be signed in.")
        case CalendarWriteError.readOnly: String(localized: "That calendar is read-only.")
        case CalendarWriteError.notInvited: String(localized: "You are not on this invitation any more.")
        case CalendarWriteError.noSuchObject: String(localized: "This date is not part of the event any more.")
        case CalendarActions.Failure.nothingToImport, CalendarWriteError.nothingToSave:
            String(localized: "The file has no events or tasks to import.")
        case is DirectoryParseError: String(localized: "The file is not a calendar file this app can read.")
        default: String(localized: "Could not save to the calendar.")
        }
    }

    /// The mirror's bytes when it has them, else the exporter's one-shot download into a
    /// temporary file — the same two sources Quick Look uses.
    private func bytes(of attachment: AttachmentRecord, messageId: Int64) async throws -> Data {
        if let data = attachment.data, !data.isEmpty { return data }
        guard let exporter = services.exporter else { throw MailAssetError.notStored }
        let url = FileManager.default.temporaryDirectory
            .appending(path: "calendar-import-\(UUID().uuidString).ics")
        defer { try? FileManager.default.removeItem(at: url) }
        try await exporter.export(.attachment(id: attachment.attachmentId), messageId: messageId, to: url)
        return try Data(contentsOf: url)
    }
}

extension MailStore {
    /// Every address the user of a login goes by, lowercased: its mail accounts, their aliases, and
    /// what the server says about the person, which is what its calendars invite.
    nonisolated func ownAddresses(account: AccountRecord, loginId: Int64) async -> Set<String> {
        let accounts = (try? await accounts(identity: account.identity)) ?? [account]
        var found = Set<String>()
        for each in accounts {
            found.insert(each.emailAddress.lowercased())
            for alias in (try? await aliases(accountId: each.id)) ?? [] { found.insert(alias.email.lowercased()) }
        }
        if let json = try? await metaValue(forKey: MailStore.calendarOwnAddressesKey(loginId: loginId)),
            let known = try? JSONDecoder().decode(Set<String>.self, from: Data(json.utf8))
        {
            found.formUnion(known.map { $0.lowercased() })
        }
        return found
    }
}
