// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore

/// One date an event happens on.
nonisolated struct EventDate: Hashable, Identifiable, Sendable {
    let id: ICalRecurrenceID
    let start: Date
    let end: Date
    let isAllDay: Bool

    var interval: DateInterval { DateInterval(start: start, end: max(start, end)) }
    func isSameTime(as other: Self) -> Bool {
        start == other.start && end == other.end && isAllDay == other.isAllDay
    }

    init(_ occurrence: ICalOccurrence) {
        id = occurrence.recurrenceID
        start = occurrence.start
        end = occurrence.end
        isAllDay = occurrence.isAllDay
    }
}

/// What an invitation says once the calendar and the other messages about the event are known
/// ([ADR-0215](../../../docs/decisions/0215-the-card-shows-the-event-the-calendar-has.md)).
nonisolated struct InvitationReading: Equatable, Sendable {
    /// The event as a calendar of the login has it.
    struct Copy: Equatable, Sendable {
        let objectId: Int64
        let calendarId: Int64
        let calendar: ICalendar
    }

    /// Another message about the event.
    struct Mail: Equatable, Sendable {
        let messageId: Int64
        let sentAt: Int64
        let invitation: CalendarInvitation
    }

    /// What is different from the version before. Only what changed is set.
    struct Change: Equatable, Sendable {
        var time: EventDate?
        var title: String?
        var location: String?

        var isEmpty: Bool { time == nil && title == nil && location == nil }
    }

    /// A date of the series the user answered on its own.
    struct DatedAnswer: Equatable, Identifiable, Sendable {
        let date: EventDate
        let partstat: ICalPartstat
        var id: ICalRecurrenceID { date.id }
    }

    /// How many of the guests said what.
    struct Guests: Equatable, Sendable {
        var accepted = 0
        var tentative = 0
        var declined = 0
        var waiting = 0

        var count: Int { accepted + tentative + declined + waiting }
    }

    let state: CalendarInvitation.State
    /// What to describe: the event of this message, or as it is now when that is newer.
    let subject: CalendarInvitation
    var event: ICalEvent { subject.event }
    /// The dates to come, ten at most. When all are over, the last one.
    let dates: [EventDate]
    let isRecurring: Bool
    /// The calendar has a newer version than this message, or another message brought one.
    let isOutdated: Bool
    let change: Change?
    let answeredDates: [DatedAnswer]
    /// Nil while nothing but this message's own list is known, which is as old as the message.
    let guests: Guests?
    /// Where the event is, and where an answer goes.
    let calendarId: Int64?
    /// No calendar has the event at this time.
    let isMissingFromCalendar: Bool

    static let shownDates = 10

    // MARK: - Reading

    /// - Parameters:
    ///   - copies: the event in the login's calendars, the user's own first.
    ///   - mails: every message about the event. This one may be among them.
    init(
        _ invitation: CalendarInvitation, copies: [Copy] = [], mails: [Mail] = [], addresses: Set<String>,
        guest: MeetingAttendee? = nil, now: Date, timeZone: TimeZone
    ) {
        let own = Version(invitation.calendar, invitation.event, timeZone: timeZone)
        let isAnswer = invitation.method == .reply
        // Somebody else's copy, in a calendar shared with the user, says nothing about the user.
        let held = copies.lazy.compactMap { copy -> (copy: Copy, version: Version)? in
            guard let version = Version(copy.calendar, about: invitation, timeZone: timeZone),
                CalendarInvitation.me(on: version.event, addresses: addresses) != nil
            else { return nil }
            return (copy, version)
        }.first
        let others = mails.compactMap { mail -> (mail: Mail, version: Version)? in
            guard mail.invitation.method == .request || mail.invitation.method == .cancel,
                let version = Version(mail.invitation.calendar, about: invitation, timeZone: timeZone)
            else { return nil }
            return (mail, version)
        }

        // The newest version anybody has told us about. The calendar's wins a tie.
        var newest = (version: own, isCancelled: invitation.method == .cancel || own.isCancelled, isNewer: false)
        for other in others where other.version.sequence >= newest.version.sequence {
            let isCancelled = other.mail.invitation.method == .cancel || other.version.isCancelled
            if other.version.sequence > newest.version.sequence {
                newest = (other.version, isCancelled, true)
            } else if isCancelled {
                newest.isCancelled = true
            }
        }
        if let held, held.version.sequence >= newest.version.sequence {
            let isNewer = held.version.sequence > own.sequence
            // The mail that cancels it can be here before the calendar hears of it.
            let isCancelled =
                held.version.isCancelled
                || (newest.isCancelled && held.version.sequence == newest.version.sequence)
            newest = (held.version, isCancelled, isNewer)
        }
        let isDescribed = newest.isNewer || isAnswer
        let shown = isDescribed ? newest.version : own

        let answered = held.map { held -> ICalPartstat in
            // An answer to 10:00 is not one to 15:00 (ADR-0172).
            guard held.version.sequence >= shown.sequence || held.version.happensWhen(shown) else {
                return .needsAction
            }
            return CalendarInvitation.me(on: held.version.event, addresses: addresses, receivedBy: guest)?.partstat
                ?? .needsAction
        }
        var offered = shown.calendar
        if newest.isNewer, let slot = invitation.event.component.property("RECURRENCE-ID") {
            // The newer version can be a whole series. An answer to this message still covers only
            // the occurrence it named, both in the list and on the card.
            var occurrence = shown.event.component
            if occurrence.property("RECURRENCE-ID") == nil { occurrence.addProperty(slot) }
            offered.root.components = shown.calendar.timezones + [occurrence]
        }
        let subject = CalendarInvitation(
            id: invitation.id, method: invitation.method, calendar: offered, event: shown.event)
        self.subject = subject
        state =
            newest.isCancelled && !isAnswer
            ? .cancelled
            : isAnswer
                ? invitation.state(addresses: addresses, now: now)
                : invitation.method == .cancel && newest.isNewer
                    ? .informational : subject.state(addresses: addresses, guest: guest, answered: answered, now: now)

        dates = shown.dates(from: now, timeZone: timeZone)
        isRecurring = shown.isSeries
        isOutdated = newest.isNewer && !isAnswer
        calendarId = held?.copy.calendarId
        isMissingFromCalendar = held.map { !$0.version.happensWhen(shown) } ?? true

        let before: Version? =
            if isOutdated {
                own
            } else if isAnswer {
                nil
            } else {
                (others.map(\.version) + [held?.version].compactMap(\.self))
                    .filter { $0.sequence < shown.sequence }.max { $0.sequence < $1.sequence }
            }
        change = before.map { shown.change(since: $0) }.flatMap { $0.isEmpty ? nil : $0 }
        answeredDates =
            held?.version.answeredDates(addresses: addresses, guest: guest, now: now, timeZone: timeZone) ?? []
        guests = Self.guests(
            of: held?.version ?? shown, replies: mails.filter { $0.invitation.method == .reply },
            isKnown: held != nil, addresses: addresses)
    }

    // MARK: - Guests

    /// The answers on the event, and those in REPLY messages for whoever has none there: a server
    /// that does not know the guest leaves theirs in the mail.
    static func guests(of version: Version, replies: [Mail], isKnown: Bool, addresses: Set<String>) -> Guests? {
        let organizer = version.event.organizer?.email
        var answers: [String: ICalPartstat] = [:]
        for mail in replies.sorted(by: { $0.sentAt < $1.sentAt }) {
            let reply = mail.invitation.event
            guard reply.sequence >= version.sequence, mail.invitation.calendar.recurrenceID(of: reply.component) == nil,
                let guest = reply.attendees.first, let email = guest.email, let partstat = guest.partstat
            else { continue }
            answers[email] = partstat
        }
        guard isKnown || !answers.isEmpty else { return nil }
        var guests = Guests()
        var isOnlyMe = true
        for person in version.event.attendees where person.email != organizer {
            if person.email.map({ !addresses.contains($0) }) ?? true { isOnlyMe = false }
            var partstat = person.partstat ?? .needsAction
            if partstat == .needsAction, let email = person.email { partstat = answers[email] ?? partstat }
            switch partstat {
            case .accepted: guests.accepted += 1
            case .tentative: guests.tentative += 1
            case .declined: guests.declined += 1
            default: guests.waiting += 1
            }
        }
        return isOnlyMe ? nil : guests
    }
}

extension InvitationReading {
    /// The part of an object an invitation is about: the series, or the one date it is for.
    nonisolated struct Version: Equatable, Sendable {
        let calendar: ICalendar
        let event: ICalEvent
        /// The first time it happens, which is what two versions are compared by.
        let date: EventDate?

        var sequence: Int { event.sequence }
        var isCancelled: Bool { event.status?.uppercased() == "CANCELLED" }
        var isSeries: Bool {
            event.component.property("RRULE") != nil || event.component.property("RDATE") != nil
        }

        init(_ calendar: ICalendar, _ event: ICalEvent, timeZone: TimeZone) {
            self.calendar = calendar
            self.event = event
            date = Self.date(of: event, in: calendar, timeZone: timeZone)
        }

        init?(_ calendar: ICalendar, about invitation: CalendarInvitation, timeZone: TimeZone) {
            let part: ICalEvent?
            if let date = invitation.calendar.recurrenceID(of: invitation.event.component) {
                part = calendar.component(at: date).map { component in
                    var component = component
                    for name in ["RRULE", "RDATE", "EXDATE"] { component.removeProperties(name) }
                    return ICalEvent(component: component)
                }
            } else {
                // One that only has a changed date says nothing about the series.
                part = calendar.events.first { $0.component.property("RECURRENCE-ID") == nil }
            }
            guard let part, part.uid == invitation.uid else { return nil }
            self.init(calendar, part, timeZone: timeZone)
        }

        private static func date(of event: ICalEvent, in calendar: ICalendar, timeZone: TimeZone) -> EventDate? {
            var alone = ICalendar()
            var component = event.component
            for name in ["RRULE", "RDATE", "EXDATE", "RECURRENCE-ID"] { component.removeProperties(name) }
            alone.root.components = calendar.timezones + [component]
            return alone.occurrences(in: .distantPast..<(.distantFuture), displayZone: timeZone, limit: 1)
                .occurrences.first.map(EventDate.init)
        }

        /// Whether two versions happen at the same times.
        func happensWhen(_ other: Self) -> Bool {
            guard let date, let theirs = other.date else { return date == nil && other.date == nil }
            return date.isSameTime(as: theirs)
                && ["RRULE", "RDATE"].allSatisfy {
                    event.component.properties($0).map(\.rawValue)
                        == other.event.component.properties($0).map(\.rawValue)
                }
        }

        func change(since old: Self) -> Change {
            var change = Change()
            if let date, let before = old.date, !date.isSameTime(as: before) { change.time = before }
            if let title = old.event.summary, !title.isEmpty, title != event.summary { change.title = title }
            if let place = old.event.location, !place.isEmpty, place != event.location { change.location = place }
            return change
        }

        /// Two years are enough for ten dates of anything but a yearly series.
        private static let horizon: TimeInterval = 2 * 366 * 86_400

        func dates(from now: Date, timeZone: TimeZone) -> [EventDate] {
            guard isSeries, let bounds = calendar.bounds() else { return [date].compactMap(\.self) }
            let from = max(now, bounds.firstStart.addingTimeInterval(-86_400))
            let ahead = calendar.occurrences(
                in: from..<from.addingTimeInterval(Self.horizon), displayZone: timeZone, limit: 50
            ).occurrences.prefix(shownDates)
            if !ahead.isEmpty { return ahead.map(EventDate.init) }
            guard let last = bounds.lastEnd else { return [date].compactMap(\.self) }
            return calendar.occurrences(
                in: last.addingTimeInterval(-86_400 * 2)..<last.addingTimeInterval(86_400), displayZone: timeZone
            ).occurrences.suffix(1).map(EventDate.init)
        }

        func answeredDates(
            addresses: Set<String>, guest: MeetingAttendee?, now: Date, timeZone: TimeZone
        ) -> [DatedAnswer] {
            guard isSeries else { return [] }
            let usual =
                CalendarInvitation.me(on: event, addresses: addresses, receivedBy: guest)?.partstat ?? .needsAction
            return calendar.occurrences(
                in: now..<now.addingTimeInterval(Self.horizon), displayZone: timeZone, limit: 50
            ).occurrences.compactMap { occurrence in
                guard occurrence.isOverride,
                    let me = CalendarInvitation.me(
                        on: ICalEvent(component: occurrence.component), addresses: addresses, receivedBy: guest),
                    let partstat = me.partstat, partstat != usual, partstat != .needsAction
                else { return nil }
                return DatedAnswer(date: EventDate(occurrence), partstat: partstat)
            }
        }
    }
}

extension InvitationReading.Mail {
    /// The first event of the message, which is the one its UID in the mirror is read from.
    nonisolated init?(_ record: InvitationMessageRecord) {
        guard let invitation = CalendarInvitation.invitations(schedulingJSON: record.schedulingJSON).first else {
            return nil
        }
        self.init(messageId: record.id, sentAt: record.sentAt, invitation: invitation)
    }
}
