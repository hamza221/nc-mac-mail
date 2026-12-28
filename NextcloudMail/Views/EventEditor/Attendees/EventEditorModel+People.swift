// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync

extension EventEditorModel {
    private var calendarInUse: Calendar { services.clock.calendar }

    /// The event's time as it is in the editor.
    var time: DateInterval { draft.times.interval(in: zones, displayZone: services.clock.timeZone) }

    /// When the event is in everybody's calendar now. Empty for one that is new.
    var savedTimes: [DateInterval] {
        isNew ? [] : [original.times.interval(in: zones, displayZone: services.clock.timeZone)]
    }

    /// Whoever invites: the one the event has, or the one it gets with its first attendee.
    var organizer: EventOrganizer? {
        guard let line = draft.organizer else { return draft.attendees.isEmpty ? nil : defaultOrganizer }
        let person = ICalAttendee(property: line)
        return EventOrganizer(email: person.email ?? line.rawValue, name: person.commonName)
    }

    /// Whether anybody can be added. Without an address to invite from the server sends nothing.
    var canInvite: Bool { canEditInvitation && (draft.organizer != nil || defaultOrganizer != nil) }

    /// Everybody on the event, lowercased, the organiser included.
    var invited: Set<String> {
        var all = Set(draft.allGuests.compactMap(\.email))
        if let email = (organizer ?? defaultOrganizer)?.email { all.insert(email.lowercased()) }
        return all
    }

    /// Save, including Reply with meeting, must not drop an address still in the field (ADR-0160).
    func resolveTypedAttendees() -> String? {
        guard !attendeeText.isEmpty else { return nil }
        guard canInvite else { return String(localized: "Choose a calendar that can invite people.") }
        var seen = invited
        var people: [EventInvitee] = []
        var remaining: [String] = []
        var problem: String?
        for address in AddressParser.parseList(attendeeText) {
            if !address.isValid {
                problem = problem ?? String(localized: "Choose a person or enter a complete email address.")
            } else if !seen.insert(address.key).inserted {
                problem = problem ?? String(localized: "\(address.email) is already on the guest list.")
            } else {
                people.append(EventInvitee(email: address.email, name: address.label))
                continue
            }
            remaining.append(address.formatted)
        }
        invite(people)
        attendeeText = remaining.joined(separator: ", ")
        return problem
    }

    func invite(_ people: [EventInvitee]) {
        guard canInvite else { return }
        draft.invite(people, organizer: (organizer ?? defaultOrganizer)?.email)
    }

    /// Changes the time to one that was suggested or picked. A day becomes hours, and the other way round,
    /// where the event may.
    func move(to time: DateInterval, isAllDay: Bool) {
        guard canEditInvitation else { return }
        if isAllDay != draft.times.isAllDay {
            guard canChangeAllDay else { return }
            setAllDay(isAllDay)
        }
        let (zones, zone) = (zones, services.clock.timeZone)
        changeTimes { $0.move(to: time, in: zones, displayZone: zone) }
    }

    // MARK: - Whose times to ask for

    /// The organiser first, whose own times count as well.
    var peopleToAsk: [String] {
        var seen: Set<String> = []
        return ([organizer?.email.lowercased()].compactMap(\.self) + draft.guestAddresses)
            .filter { seen.insert($0).inserted }
    }

    func timesQuery(for addresses: [String], around time: DateInterval) -> AttendeeTimesQuery? {
        guard let group else { return nil }
        return AttendeeTimesQuery(
            addresses: addresses, interval: AttendeeTimesQuery.interval(around: time, calendar: calendarInUse),
            loginId: group.loginId, sessionId: group.sessionId, isOffline: services.isOffline())
    }

    /// Times when everybody who is known can come.
    func suggestedTimes(_ times: AttendeeTimes, limit: Int, for time: DateInterval? = nil) -> [DateInterval] {
        guard let query = times.query else { return [] }
        return times.times.suggestions(
            for: time ?? self.time, isAllDay: draft.times.isAllDay, of: peopleToAsk, within: query.interval,
            now: services.now(), calendar: calendarInUse, limit: limit)
    }

    /// The user's own calendars that never make them busy, where the organiser is the user: what is in them
    /// is missing from the answer.
    var calendarsLeftOut: [String] {
        guard let group, calendar?.isDelegated == false else { return [] }
        return group.calendars.filter { $0.info.group == .own && $0.isTransparent }.map(\.info.name)
    }

    /// Follows one row of a login's answers until the task is cancelled.
    func followAnswer<Value: Decodable & Sendable>(
        _ kind: SchedulingKind, _ key: String, as _: Value.Type, _ apply: (SchedulingAnswer<Value>) -> Void
    ) async {
        guard let loginId = group?.loginId else { return }
        do {
            for try await row in services.store.observeServerResult(kind: kind.rawValue, key: key, loginId: loginId) {
                if let row { apply(SchedulingAnswer<Value>(row)) }
            }
        } catch {
            Self.logger.error("an answer is not followed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }
}
