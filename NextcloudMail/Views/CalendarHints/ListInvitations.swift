// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Observation
import SwiftUI

/// What the calendar says in the message list: the invitations among its rows, and what is still to come
/// today ([ADR-0245](../../../docs/decisions/0245-the-list-reads-its-invitations-at-once.md)).
///
/// It belongs to the list's model and not to a view, because the menus that act on the list's selection
/// ask it too. ``InvitationFollower`` keeps it up to date while a list is on screen.
@MainActor
@Observable
final class ListInvitations {
    /// By local message id, for the rows that have something to say.
    private(set) var chips: [Int64: InvitationChip] = [:]
    /// Today's events that make the user busy, by when they end.
    private(set) var today: [CalendarClash] = []

    /// What an answer needs, by message.
    @ObservationIgnored private var answerable: [Int64: Answerable] = [:]

    private nonisolated struct Answerable: Sendable {
        let invitation: CalendarInvitation
        let loginId: Int64
        let address: String
    }

    private nonisolated struct Identity: Sendable {
        let addresses: Set<String>
        let receivers: [Int64: MeetingAttendee]
    }

    private nonisolated struct Reading: Sendable {
        var chips: [Int64: InvitationChip] = [:]
        var answerable: [Int64: Answerable] = [:]
        /// The UID and the time of each open invitation, for what overlaps with it.
        var open: [Int64: (key: InvitationKey, time: DateInterval)] = [:]
    }

    /// Beyond this nobody plans, and the days between would have to be worked out.
    nonisolated static let horizon: TimeInterval = 366 * 86_400

    func chip(_ messageId: Int64) -> InvitationChip? { chips[messageId] }

    /// Mail says nothing about the calendar any more.
    func clear() {
        if !chips.isEmpty { chips = [:] }
        if !today.isEmpty { today = [] }
        answerable = [:]
    }

    // MARK: - The rows

    /// Follows the invitations among `messageIds` until cancelled. What was there stays until the new
    /// answer, so that scrolling does not make chips blink.
    func follow(_ messageIds: [Int64], shell: CalendarShell) async {
        let (logins, zone) = (shell.catalog.logins, shell.clock.timeZone)
        var identities: [Int64: Identity] = [:]
        var overlaps: Task<Void, Never>?
        defer { overlaps?.cancel() }
        do {
            for try await window in shell.store.observeInvitations(messageIds: messageIds) {
                for loginId in Set(window.rows.values.map(\.loginId)) where identities[loginId] == nil {
                    identities[loginId] = await Self.identity(of: loginId, among: logins, store: shell.store)
                }
                let (known, now) = (identities, shell.clock.now)
                let reading = await Task.detached(priority: .userInitiated) {
                    Self.read(window, identities: known, now: now, timeZone: zone)
                }.value
                guard !Task.isCancelled else { return }
                show(reading)
                overlaps?.cancel()
                overlaps =
                    reading.open.isEmpty
                    ? nil : Task { await self.followOverlaps(reading, shell: shell, logins: logins, timeZone: zone) }
            }
        } catch {
            calendarLog.error("invitations in the list stopped: \(RenderFailure.label(error), privacy: .public)")
        }
    }

    /// Nil for a login without calendars: there is nothing an answer could go to.
    private static func identity(
        of loginId: Int64, among logins: [CalendarLogin], store: MailStore
    ) async -> Identity? {
        guard logins.contains(where: { $0.calendars.first?.loginId == loginId }),
            let login = try? await store.logins().first(where: { $0.id == loginId }),
            let accounts = try? await store.accounts(identity: login.identity), let account = accounts.first
        else { return nil }
        var receivers: [Int64: MeetingAttendee] = [:]
        for account in accounts where !account.emailAddress.isEmpty {
            receivers[account.id] = MeetingAttendee(name: account.name, email: account.emailAddress)
        }
        return Identity(
            addresses: await store.ownAddresses(account: account, loginId: loginId), receivers: receivers)
    }

    private nonisolated static func read(
        _ window: InvitationWindow, identities: [Int64: Identity], now: Date, timeZone: TimeZone
    ) -> Reading {
        var result = Reading()
        let carriers = Dictionary(grouping: window.rows, by: \.value).mapValues { $0.map(\.key) }
        for (key, facts) in window.facts {
            guard let identity = identities[key.loginId] else { continue }
            let own = identity.addresses
            let mails = facts.messages.compactMap(InvitationReading.Mail.init)
            let copies = facts.objects.compactMap { object in
                (try? ICalendar.parse(object.ics)).map {
                    InvitationReading.Copy(objectId: object.id, calendarId: object.calendarId, calendar: $0)
                }
            }
            for messageId in carriers[key] ?? [] {
                guard let mail = mails.first(where: { $0.messageId == messageId }) else { continue }
                let guest = window.accountIds[messageId].flatMap { identity.receivers[$0] }
                let reading = InvitationReading(
                    mail.invitation, copies: copies, mails: mails, addresses: own, guest: guest, now: now,
                    timeZone: timeZone)
                guard let chip = InvitationChip(reading, now: now) else { continue }
                if chip.canAnswer {
                    // Forwarded requests must go through the card's guest-list warning.
                    guard let address = mail.invitation.me(in: own, receivedBy: guest)?.email,
                        mail.invitation.event.attendee(matching: address) != nil,
                        reading.subject.me(in: own, receivedBy: guest)?.email == address,
                        reading.event.attendee(matching: address) != nil
                    else { continue }
                    result.answerable[messageId] = Answerable(
                        invitation: reading.subject, loginId: key.loginId, address: address)
                }
                result.chips[messageId] = chip
                if chip.answer == .needed, chip.date.start < now.addingTimeInterval(horizon) {
                    result.open[messageId] = (key, chip.date.interval)
                }
            }
        }
        return result
    }

    private func show(_ reading: Reading) {
        answerable = reading.answerable
        var new = reading.chips
        // What overlaps is read again in a moment. Until then the last answer stands for the same time.
        for (id, chip) in new where chips[id]?.date == chip.date { new[id]?.clashes = chips[id]?.clashes ?? [] }
        if new != chips { chips = new }
    }

    private func followOverlaps(
        _ reading: Reading, shell: CalendarShell, logins: [CalendarLogin], timeZone: TimeZone
    ) async {
        let open = reading.open
        let times = open.values.map(\.time)
        guard let start = times.map(\.start).min(), let end = times.map(\.end).max() else { return }
        let query = CalendarEventsQuery(
            interval: DateInterval(start: start, end: max(end, start.addingTimeInterval(1))), timeZone: timeZone,
            logins: logins, options: CalendarDisplayOptions(showsDeclined: false, showsTasks: false))
        let ranges = times.map {
            Int64(
                $0.start.timeIntervalSince1970)..<max(
                    Int64($0.end.timeIntervalSince1970.rounded(.up)), Int64($0.start.timeIntervalSince1970) + 1)
        }
        do {
            for try await objects in shell.store.observeCalendarObjects(overlappingAnyOf: ranges) {
                guard let snapshot = await shell.expander.snapshot(of: objects, for: query) else { return }
                var new = chips
                for (id, invitation) in open {
                    let itself = Set(objects.filter { $0.uid == invitation.key.uid }.map(\.id))
                    new[id]?.clashes =
                        CalendarBusy.clashes(
                            at: [invitation.time], in: snapshot.entries.values, ignoring: itself
                        ).first ?? []
                }
                if new != chips { chips = new }
            }
        } catch {
            calendarLog.error("overlaps in the list stopped: \(RenderFailure.label(error), privacy: .public)")
        }
    }

    // MARK: - Today

    /// Follows today's events that have a time and make the user busy.
    func followToday(shell: CalendarShell) async {
        let calendar = shell.clock.calendar
        let start = shell.clock.today.start(in: shell.clock.timeZone)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        let query = CalendarEventsQuery(
            interval: DateInterval(start: start, end: end), timeZone: shell.clock.timeZone,
            logins: shell.catalog.logins)
        let range = Int64(start.timeIntervalSince1970)..<Int64(end.timeIntervalSince1970)
        do {
            for try await objects in shell.store.observeCalendarObjects(overlapping: range) {
                guard let snapshot = await shell.expander.snapshot(of: objects, for: query) else { return }
                let timed = snapshot.entries.values.filter { !$0.event.isAllDay && $0.event.end > $0.event.start }
                let new =
                    (CalendarBusy.clashes(at: [query.interval], in: Array(timed)).first ?? [])
                    .filter { $0.end <= end }.sorted { ($0.end, $0.title) < ($1.end, $1.title) }
                if new != today { today = new }
            }
        } catch {
            calendarLog.error("today's events stopped: \(RenderFailure.label(error), privacy: .public)")
        }
    }

    // MARK: - Answering

    /// The chip changes when the mirror does, like the card.
    ///
    /// - Returns: why it could not be queued, for the user.
    func answer(_ messageId: Int64, as partstat: ICalPartstat, shell: CalendarShell) async -> String? {
        guard let held = answerable[messageId],
            let login = shell.catalog.logins.first(where: { $0.calendars.first?.loginId == held.loginId })
        else { return String(localized: "This invitation cannot be answered any more.") }
        do {
            guard let writer = shell.writer(login.id) else { throw CalendarActions.Failure.noQueue }
            let calendars = CalendarObjects.eventCalendars(try await shell.store.calendars(loginId: held.loginId))
            guard let target = CalendarObjects.preferred(calendars)?.id else {
                return String(localized: "There is no calendar to save your answer to.")
            }
            try await writer.answer(
                held.invitation.calendar, as: partstat, addresses: [held.address], in: target)
            return nil
        } catch {
            calendarLog.error("answer from the list failed: \(RenderFailure.label(error), privacy: .public)")
            return MessageCalendarModel.sentence(for: error)
        }
    }
}

/// Keeps a list's ``ListInvitations`` on the rows that are on screen.
struct InvitationFollower: ViewModifier {
    let model: MessageListStore

    /// Not there in a test that shows only a list.
    @Environment(AppSession.self) private var session: AppSession?

    private struct Source: Equatable {
        var messageIds: [Int64] = []
        let logins: [CalendarLogin]
        let timeZone: TimeZone
        let today: CivilDay
    }

    /// Nil while mail says nothing about the calendar.
    private var shell: CalendarShell? { session.map(\.calendar).flatMap { $0.isInMail ? $0 : nil } }

    private func source(_ messageIds: [Int64]) -> Source? {
        shell.map {
            Source(
                messageIds: messageIds, logins: $0.catalog.logins, timeZone: $0.clock.timeZone, today: $0.clock.today)
        }
    }

    func body(content: Content) -> some View {
        let rows = source(model.visibleIds)
        content
            .task(id: rows) {
                guard let shell else { return model.invitations.clear() }
                await model.invitations.follow(model.visibleIds, shell: shell)
            }
            .task(id: source([])) {
                guard let shell else { return }
                await model.invitations.followToday(shell: shell)
            }
    }
}

/// Accept, Maybe and Decline on top of a row's menu, for one message whose invitation is still ahead.
struct InvitationAnswerItems: View {
    let context: TriageContext
    let messageIds: Set<Int64>

    @Environment(AppSession.self) private var session: AppSession?

    var body: some View {
        if let shell = session?.calendar, shell.isInMail, messageIds.count == 1, let id = messageIds.first,
            let invitations = context.listStore?.invitations, let chip = invitations.chip(id), chip.canAnswer
        {
            button("Accept", .accepted, isGiven: chip.answer == .accepted, id, invitations, shell)
            button("Maybe", .tentative, isGiven: chip.answer == .tentative, id, invitations, shell)
            button("Decline", .declined, isGiven: chip.answer == .declined, id, invitations, shell)
            Divider()
        }
    }

    private func button(
        _ title: LocalizedStringKey, _ partstat: ICalPartstat, isGiven: Bool, _ id: Int64,
        _ invitations: ListInvitations, _ shell: CalendarShell
    ) -> some View {
        Button(title) {
            Task {
                if let failure = await invitations.answer(id, as: partstat, shell: shell) {
                    context.actions.notice = failure
                }
            }
        }
        .disabled(isGiven)
    }
}
