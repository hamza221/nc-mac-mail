// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// One iMIP object the server found in a message (`messageBody.schedulingJSON`, the web's
/// `scheduling` array), and everything the card decides from it. Values only.
nonisolated struct CalendarInvitation: Equatable, Identifiable {
    enum Method: Equatable {
        case request
        case reply
        case cancel
        case other(String)

        init(_ raw: String) {
            switch raw.uppercased() {
            case "REQUEST": self = .request
            case "REPLY": self = .reply
            case "CANCEL": self = .cancel
            default: self = .other(raw)
            }
        }
    }

    /// What the card says and offers — the web `Imip.vue`'s branches.
    enum State: Equatable {
        /// REQUEST, the user is an attendee, no answer yet, and the event is ahead.
        case invited
        /// REQUEST the user answered: on the event in their calendar, or already carried by the
        /// attached copy.
        case answered(ICalPartstat)
        /// REQUEST whose dates are behind us.
        case past
        /// REQUEST with no attendee matching any of the login's addresses.
        case notAttendee
        /// REPLY from one attendee.
        case replied(name: String, partstat: ICalPartstat?)
        /// REPLY with zero or several attendees ("This event was updated").
        case updated
        case cancelled
        /// A method the card does not handle (PUBLISH, COUNTER…), or an event the user organises:
        /// details only.
        case informational
    }

    /// The server's part id (`"1.2"`), stable for the message.
    let id: String
    let method: Method
    /// The attached object as sent, METHOD included.
    let calendar: ICalendar
    let event: ICalEvent

    var uid: String? { event.uid }

    /// Every iMIP object in a body's `schedulingJSON`. Entries that do not parse, or carry no
    /// VEVENT, are dropped: the card has nothing to show for them.
    static func invitations(schedulingJSON: String?) -> [CalendarInvitation] {
        guard let schedulingJSON,
            let entries = try? JSONDecoder().decode([AnyJSON].self, from: Data(schedulingJSON.utf8))
        else { return [] }
        return entries.enumerated().compactMap { index, entry in
            guard let fields = entry.objectValue,
                let contents = fields["contents"]?.stringValue,
                let calendar = try? ICalendar.parse(contents),
                let event = calendar.events.first
            else { return nil }
            let method = fields["method"]?.stringValue ?? calendar.method ?? ""
            return CalendarInvitation(
                id: fields["id"]?.stringValue ?? String(index),
                method: Method(method),
                calendar: calendar,
                event: event
            )
        }
    }

    /// The line of `event` that is the user: an ATTENDEE with one of `addresses` (lowercased), else
    /// the ORGANIZER. The one place that decides which of the user's addresses answers.
    ///
    /// The web looks at ORGANIZER first, among one principal's addresses. Here `addresses` holds
    /// every account of the login, and one account inviting another would answer as the organiser.
    static func me(on event: ICalEvent, addresses: Set<String>) -> ICalAttendee? {
        let isMine = { (line: ICalAttendee) in line.email.map(addresses.contains) ?? false }
        return event.attendees.first(where: isMine) ?? event.organizer.flatMap { isMine($0) ? $0 : nil }
    }

    func me(in addresses: Set<String>) -> ICalAttendee? { Self.me(on: event, addresses: addresses) }

    /// - Parameter answered: the answer on the event in the user's calendar, which speaks instead of
    ///   the attached copy. Nil when no calendar has the event.
    func state(addresses: Set<String>, answered: ICalPartstat? = nil, now: Date = Date()) -> State {
        switch method {
        case .request:
            guard let me = me(in: addresses) else { return .notAttendee }
            guard let address = me.email, event.attendee(matching: address) != nil else { return .informational }
            if let partstat = answered ?? me.partstat, partstat != .needsAction { return .answered(partstat) }
            return isInFuture(now: now) ? .invited : .past
        case .reply:
            let attendees = event.attendees
            guard attendees.count == 1, let attendee = attendees.first else { return .updated }
            return .replied(name: attendee.commonName ?? attendee.email ?? attendee.uri, partstat: attendee.partstat)
        case .cancel:
            return .cancelled
        case .other:
            return .informational
        }
    }

    /// Whether any date of it is still to come or going on. An invitation without a time is ahead.
    func isInFuture(now: Date) -> Bool {
        guard let bounds = calendar.bounds(), let last = bounds.lastEnd else { return true }
        return last > now
    }
}
