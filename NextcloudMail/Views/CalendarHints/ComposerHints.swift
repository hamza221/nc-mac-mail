// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Observation

/// What the calendar tells one composer: the day beside the text and the times picked in it, what the
/// text collides with, which recipients are away, and the next meeting with one of them.
///
/// Nothing here can stop a message from being sent: the composer's warnings do not know this type
/// ([ADR-0248](../../../docs/decisions/0248-the-composer-has-a-day-of-its-own.md)).
@MainActor
@Observable
final class ComposerHints {
    /// A recipient who is away, for one line.
    nonisolated struct Away: Equatable, Identifiable, Sendable {
        let userId: String
        let name: String
        let until: Date
        let replacement: String?
        var id: String { userId }
    }

    /// The next meeting that a recipient is in.
    nonisolated struct Meeting: Equatable, Sendable {
        let name: String
        let start: Date
        let end: Date
    }

    /// Nil while mail says nothing about the calendar, and then every view of this is empty.
    private(set) var shell: CalendarShell?
    /// This composer's own day. The one in the main window belongs to the message there.
    private(set) var focus: AgendaFocus?
    var isDayOpen = false
    /// The times picked in the day, in order. None overlaps another.
    private(set) var picks: [DateInterval] = []

    private(set) var login: PeopleLogin?
    private(set) var found: FoundDate?
    private(set) var clashes: [CalendarClash] = []
    private(set) var away: [Away] = []
    private(set) var meeting: Meeting?

    /// More people than this get no question each: they are a list and not a conversation.
    nonisolated static let askedPeople = 10
    /// Nobody holds a message back for longer.
    nonisolated static let meetingReach: TimeInterval = 14 * 86_400
    /// What a composer is to ``AgendaFocus``, which counts in messages.
    private static let itself: Int64 = 0

    func connect(_ new: CalendarShell?) {
        guard new !== shell else { return }
        shell = new
        focus = new.map { AgendaFocus(clock: $0.clock) }
        focus?.messageOpened(Self.itself)
        if new == nil {
            isDayOpen = false
            picks = []
            clashes = []
            found = nil
            away = []
            meeting = nil
        }
    }

    func resolve(accountId: Int64?) async {
        guard let shell, accountId != nil else { return login = nil }
        login = await PeopleLogin.resolve(store: shell.store, accountId: accountId)
    }

    // MARK: - Picked times

    /// A time that touches another becomes one with it.
    func pick(_ time: DateInterval) {
        guard time.duration > 0 else { return }
        var new = time
        for other in picks where other.intersects(new) {
            new = DateInterval(start: min(new.start, other.start), end: max(new.end, other.end))
        }
        picks = (picks.filter { !$0.intersects(new) } + [new]).sorted()
    }

    func move(_ old: DateInterval, to new: DateInterval) {
        guard picks.contains(old) else { return }
        picks.removeAll { $0 == old }
        pick(new)
    }

    func unpick(_ time: DateInterval) { picks.removeAll { $0 == time } }
    func clearPicks() { picks = [] }

    // MARK: - What is being written

    /// Looks for the one time in what the user wrote, counted from now.
    func read(_ text: String) async {
        guard let shell else { return }
        let finder = MessageDateFinder(sentAt: shell.clock.now, now: shell.clock.now, timeZone: shell.clock.timeZone)
        let new = await Task.detached(priority: .utility) { finder.date(in: MessageOwnText.clean(text)) }.value
        guard !Task.isCancelled, new != found else { return }
        clashes = []
        found = new
        focus?.suggest(day: new.map { shell.clock.day(of: $0.start) }, time: new?.interval, for: Self.itself)
    }

    /// Only a time can collide. A day alone is too little to say anything about.
    var question: DateInterval? { found.flatMap { $0.hasTime ? $0.interval : nil } }

    /// - Parameter uid: the event the message that is answered is about, which is not in its own way.
    func followClashes(uid: String?) async {
        clashes = []
        guard let shell, let question else { return }
        let query = CalendarBusyQuery(
            times: [question], uid: uid, logins: shell.catalog.logins, timeZone: shell.clock.timeZone)
        await shell.followBusy(query) { clashes = $0.first ?? [] }
    }

    // MARK: - Recipients

    /// Follows the absences of those recipients who are users of the login's server.
    ///
    /// - Parameter results: nil while the login's engine is not running. What is known already shows then too.
    func followAbsences(_ recipients: [ComposerAddress], results: ServerResultFetcher?) async {
        away = []
        guard let shell, let login, shell.features.has(.absence, loginId: login.loginId), !recipients.isEmpty else {
            return
        }
        let users =
            (try? await shell.store.serverUsers(withEmails: recipients.map(\.email), loginId: login.loginId)) ?? [:]
        var people: [(userId: String, name: String)] = []
        for recipient in recipients.prefix(Self.askedPeople) {
            guard let userId = users[recipient.email.lowercased()], !people.contains(where: { $0.userId == userId })
            else { continue }
            people.append((userId, recipient.label.flatMap { $0.isEmpty ? nil : $0 } ?? recipient.email))
        }
        guard !people.isEmpty else { return }
        for person in people { await results?.request(kind: .absence, key: person.userId) }
        do {
            for try await rows in shell.store.observeServerResults(
                kind: ServerResultKind.absence.rawValue, keys: people.map(\.userId))
            {
                let (now, calendar) = (shell.clock.now, shell.clock.calendar)
                let absences = Dictionary(
                    rows.filter { $0.loginId == login.loginId }.compactMap { row in
                        Self.absence(in: row).map { (row.key, $0) }
                    }, uniquingKeysWith: { first, _ in first })
                away = people.compactMap { person in
                    absences[person.userId].flatMap {
                        Away(person.userId, name: person.name, $0, now: now, calendar: calendar)
                    }
                }
            }
        } catch {
            calendarLog.error("absences stopped: \(RenderFailure.label(error), privacy: .public)")
        }
    }

    nonisolated static func absence(in row: ServerResultRecord) -> PersonAbsence? {
        guard case .ready(let data)? = try? ServerResultPayload(payloadJSON: row.payloadJSON),
            let json = try? JSONEncoder().encode(data)
        else { return nil }
        return try? JSONDecoder().decode(PersonAbsence.self, from: json)
    }

    /// Follows the next meeting that one of the recipients is in.
    func followMeeting(with recipients: [ComposerAddress]) async {
        meeting = nil
        guard let shell, !recipients.isEmpty else { return }
        let now = shell.clock.now
        let query = CalendarEventsQuery(
            interval: DateInterval(start: now, duration: Self.meetingReach), timeZone: shell.clock.timeZone,
            logins: shell.catalog.logins)
        let addresses = recipients.map(\.email)
        do {
            for try await objects in shell.store.observeCalendarObjects(
                withAnyOf: addresses, endingAfter: Int64(now.timeIntervalSince1970))
            {
                guard let snapshot = await shell.expander.snapshot(of: objects, for: query) else { return }
                let timed = snapshot.entries.values.filter { !$0.event.isAllDay && $0.event.start < query.interval.end }
                let next = ContactMeetingPair(in: Array(timed), with: addresses, now: now).next
                meeting = next.flatMap { Meeting($0, with: recipients) }
            }
        } catch {
            calendarLog.error("meetings with recipients stopped: \(RenderFailure.label(error), privacy: .public)")
        }
    }
}

extension ComposerHints.Away {
    /// Nil when it is over or still to come: the answer has every absence somebody has set.
    nonisolated init?(_ userId: String, name: String, _ absence: PersonAbsence, now: Date, calendar: Calendar) {
        guard absence.covers(DateInterval(start: now, duration: 0), calendar: calendar),
            let last = absence.day(absence.lastDay, calendar)
        else { return nil }
        self.init(
            userId: userId, name: name, until: last,
            replacement: [absence.replacementUserDisplayName, absence.replacementUserId].compactMap(\.self)
                .first { !$0.isEmpty })
    }
}

extension ComposerHints.Meeting {
    /// Named after the first recipient who is in it.
    nonisolated init?(_ event: CalendarEvent, with recipients: [ComposerAddress]) {
        let people = event.details.attendees + [event.details.organizer].compactMap(\.self)
        let present = Set(people.compactMap { $0.email?.lowercased() })
        guard let one = recipients.first(where: { present.contains($0.email.lowercased()) }) else { return nil }
        let known = people.first { $0.email?.lowercased() == one.email.lowercased() }?.name
        self.init(
            name: [one.label, known].compactMap(\.self).first { !$0.isEmpty } ?? one.email, start: event.start,
            end: event.end)
    }
}
