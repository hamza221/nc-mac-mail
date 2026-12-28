// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// The mail account that received an invitation.
nonisolated struct MeetingAttendee: Equatable, Sendable {
    let name: String?
    let email: String
}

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
        /// REQUEST on which no line is the user's, from an organiser who allows forwarding:
        /// the web's "party crasher" (nextcloud/mail#14578). Answering adds the user as an
        /// attendee.
        case uninvited
        /// `uninvited`, with the dates behind us.
        case uninvitedPast
        /// REQUEST with no attendee matching any of the login's addresses, and nobody to
        /// answer as or an organiser who forbids forwarding.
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

    /// The line of `event` that is the user: the ATTENDEE the message was sent to, else any
    /// ATTENDEE of `addresses` (the login's account and alias addresses, lowercased), else the
    /// ORGANIZER. The web searches ORGANIZER first, but only among the principal's own
    /// addresses. Here `addresses` holds every account of the login, so one account inviting
    /// another would answer as the organiser (ADR-0123).
    static func me(
        on event: ICalEvent, addresses: Set<String>, receivedBy guest: MeetingAttendee? = nil
    ) -> ICalAttendee? {
        let isMine = { (line: ICalAttendee) in line.email.map(addresses.contains) ?? false }
        let attendees = event.attendees
        if let receiver = guest?.email.lowercased(), addresses.contains(receiver),
            let line = attendees.first(where: { $0.email == receiver })
        {
            return line
        }
        return attendees.first(where: isMine) ?? event.organizer.flatMap { isMine($0) ? $0 : nil }
    }

    func me(in addresses: Set<String>, receivedBy guest: MeetingAttendee? = nil) -> ICalAttendee? {
        Self.me(on: event, addresses: addresses, receivedBy: guest)
    }

    /// The user's address as the invitation spells it — what "{address} has been invited to
    /// this event" names. Nil when no line is the user's.
    func invitedAddress(in addresses: Set<String>, receivedBy guest: MeetingAttendee? = nil) -> String? {
        guard let uri = me(in: addresses, receivedBy: guest)?.uri else { return nil }
        return String(uri.dropFirst("mailto:".count))
    }

    /// The web's `allowsInvitationForwarding`: false only when the organiser's Nextcloud
    /// wrote `X-NC-INVITATION-FORWARDING:FALSE` on the event.
    var allowsForwarding: Bool {
        event.component.property("X-NC-INVITATION-FORWARDING")?.rawValue.uppercased() != "FALSE"
    }

    /// The web's `canRespond` for someone on no line: a REQUEST whose organiser allows
    /// forwarding, and an address to answer as.
    func admitsUninvited(_ guest: MeetingAttendee?) -> Bool {
        guard method == .request, let guest, !guest.email.isEmpty else { return false }
        return allowsForwarding
    }

    /// `guest` is who answers when no line is the user's — the account the message arrived
    /// in (ADR-0123); nil keeps such an invitation `notAttendee`.
    func state(
        addresses: Set<String>, guest: MeetingAttendee? = nil, answered: ICalPartstat? = nil, now: Date = Date()
    ) -> State {
        switch method {
        case .request:
            guard let me = me(in: addresses, receivedBy: guest) else {
                guard admitsUninvited(guest) else { return .notAttendee }
                if let answered, answered != .needsAction { return .answered(answered) }
                return isInFuture(now: now) ? .uninvited : .uninvitedPast
            }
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

    /// Prepare just the attendee line. CalendarWriter merges the latest copy and sets participation
    /// on the requested dates, including when an answer is changed offline.
    func response(
        addresses: Set<String>, guest: MeetingAttendee?
    ) -> (calendar: ICalendar, address: String, joining: Bool)? {
        guard method == .request else { return nil }
        if let address = me(in: addresses, receivedBy: guest)?.email {
            guard event.attendee(matching: address) != nil else { return nil }
            return (calendar, address, false)
        }
        guard let guest, admitsUninvited(guest) else { return nil }
        let address = guest.email.lowercased()
        let line = Self.attendeeLine(guest)
        var copy = calendar
        for index in copy.root.components.indices {
            let component = copy.root.components[index]
            guard component.name.caseInsensitiveCompare("VEVENT") == .orderedSame,
                ICalEvent(component: component).attendee(matching: address) == nil
            else { continue }
            copy.root.components[index].addProperty(line)
        }
        return (copy, address, true)
    }

    private static func attendeeLine(_ guest: MeetingAttendee) -> DirectoryProperty {
        let name = guest.name.flatMap { $0.isEmpty ? nil : $0 }
        let parameters = name.map { [DirectoryParameter(name: "CN", values: [$0])] } ?? []
        return DirectoryProperty(name: "ATTENDEE", parameters: parameters, value: "mailto:\(guest.email)")
    }
}
