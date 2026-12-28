// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import NCMailCore

/// Putting somebody's answer to an invitation onto the copy of the event a calendar has.
enum CalendarAnswer {
    /// `current` with what the invitation is about, answered. An invitation to one date of a
    /// series only touches that date.
    ///
    /// For each part the newer version is kept, so answering last week's mail does not undo
    /// yesterday's change, and answering today's brings its new time along. The user's own
    /// reminders stay either way.
    static func merge(
        _ invitation: ICalendar, into current: ICalendar, guest: String? = nil
    ) -> (calendar: ICalendar, keys: Set<CalendarParts.Key>) {
        let ours = CalendarParts(invitation)
        var result = current
        let zones = Set(current.timezones.compactMap { $0.property("TZID")?.rawValue })
        for zone in invitation.timezones
        where zone.property("TZID").map({ !zones.contains($0.rawValue) }) ?? false {
            result.root.components.insert(zone, at: 0)
        }
        for key in ours.keys {
            guard let offered = ours[key] else { continue }
            let index = result.root.components.firstIndex {
                $0.isCalendarEntry && CalendarParts.key(of: $0, in: result) == key
            }
            guard let index else {
                result.root.components.append(offered)
                continue
            }
            let held = result.root.components[index]
            guard isNewer(offered, than: held) else {
                // A forwarded invitation's new guest belongs on the held version too. Never
                // restore other attendees the organiser removed since sending the invitation.
                if let guest, ICalEvent(component: held).attendee(matching: guest) == nil,
                    let person = ICalEvent(component: offered).attendee(matching: guest)
                {
                    result.root.components[index].addProperty(person.property)
                }
                continue
            }
            var part = offered
            part.components.removeAll { $0.name.caseInsensitiveCompare("VALARM") == .orderedSame }
            part.components += held.components("VALARM")
            result.root.components[index] = part
        }
        return (result, Set(ours.keys))
    }

    /// Sets the answer on the given parts, or on all of them.
    static func answer(
        _ calendar: ICalendar, _ partstat: ICalPartstat, comment: String?, for address: String,
        keys: Set<CalendarParts.Key>? = nil
    ) -> ICalendar {
        var result = calendar
        for index in result.root.components.indices where result.root.components[index].isCalendarEntry {
            let component = result.root.components[index]
            guard keys?.contains(CalendarParts.key(of: component, in: calendar)) ?? true else { continue }
            var event = ICalEvent(component: component)
            event.setParticipation(of: address, to: partstat, comment: comment)
            result.root.components[index] = event.component
        }
        return result
    }

    /// Sets the answer on one date of the series and leaves the series' own answer as it is. Nil when
    /// the series has no such date.
    static func answer(
        _ calendar: ICalendar, _ partstat: ICalPartstat, comment: String?, for address: String,
        on date: ICalRecurrenceID
    ) -> ICalendar? {
        guard let dated = calendar.detaching(date) else { return nil }
        let key = dated.root.components.lazy
            .filter { $0.isCalendarEntry && $0.property("RECURRENCE-ID") != nil }
            .map { CalendarParts.key(of: $0, in: dated) }
            .first { $0.slot == slot(of: date, in: dated) }
        return key.map { answer(dated, partstat, comment: comment, for: address, keys: [$0]) }
    }

    /// The date as a part's key spells it. A date without a zone is in the series' own form already.
    private static func slot(of date: ICalRecurrenceID, in calendar: ICalendar) -> String {
        CalendarParts.slot(of: DirectoryProperty(name: "RECURRENCE-ID", value: date.rawValue), in: calendar)
    }

    /// `merged` with the user's earlier answers on every part that still happens when it did: a
    /// newer text does not take an answer back (ADR-0172).
    static func keepingAnswers(of address: String, from held: ICalendar, in merged: ICalendar) -> ICalendar {
        var result = merged
        let before = CalendarParts(held)
        for index in result.root.components.indices where result.root.components[index].isCalendarEntry {
            var event = ICalEvent(component: result.root.components[index])
            guard let old = before[CalendarParts.key(of: event.component, in: merged)],
                old.schedule == event.component.schedule,
                let mine = ICalEvent(component: old).attendee(matching: address), let partstat = mine.partstat,
                partstat != event.attendee(matching: address)?.partstat
            else { continue }
            event.setParticipation(of: address, to: partstat, comment: mine.responseComment)
            result.root.components[index] = event.component
        }
        return result
    }

    /// The answer `answered` holds, onto another copy of the event. A part it does not answer keeps
    /// what the other copy says.
    static func carry(
        from answered: ICalendar, to current: ICalendar, for address: String, joining: Bool = false
    ) -> ICalendar {
        var (result, _) = merge(answered, into: current, guest: joining ? address : nil)
        let parts = CalendarParts(answered)
        for index in result.root.components.indices where result.root.components[index].isCalendarEntry {
            var event = ICalEvent(component: result.root.components[index])
            guard let part = parts[CalendarParts.key(of: event.component, in: result)],
                let mine = ICalEvent(component: part).attendee(matching: address), let partstat = mine.partstat,
                partstat != .needsAction
            else { continue }
            event.setParticipation(of: address, to: partstat, comment: mine.responseComment)
            result.root.components[index] = event.component
        }
        return result
    }

    private static func isNewer(_ one: ICalComponent, than other: ICalComponent) -> Bool {
        if one.sequence != other.sequence { return one.sequence > other.sequence }
        // `YYYYMMDDTHHMMSSZ` sorts as text, and DTSTAMP is always UTC (RFC 5545 §3.8.7.2).
        return (one.property("DTSTAMP")?.rawValue ?? "") > (other.property("DTSTAMP")?.rawValue ?? "")
    }
}
