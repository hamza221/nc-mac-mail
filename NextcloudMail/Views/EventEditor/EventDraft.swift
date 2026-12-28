// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// What the event editor shows, as a value.
///
/// It is read from a component and written back as the difference from what was read, so a line
/// nobody edited stays as another client wrote it
/// ([ADR-0210](../../../docs/decisions/0210-the-editor-writes-only-what-changed.md)).
nonisolated struct EventDraft: Equatable, Sendable {
    var title = ""
    var location = ""
    var notes = ""
    var times: ICalEventTimes
    var repetition = EventRepeat()
    /// `STATUS`; nil means confirmed.
    var status: String?
    /// `CLASS`; nil means public.
    var visibility: String?
    /// `TRANSP`; nil means busy.
    var transparency: String?
    var categories: [String] = []
    /// A CSS name (RFC 7986 §5.9); nil is the calendar's colour.
    var color: String?
    var reminders: [EventAlarm] = []
    var attachments: [ICalAttachment] = []
    /// `ORGANIZER` and `ATTENDEE` as lines. `EventGuest` reads and changes them.
    var organizer: DirectoryProperty?
    var attendees: [DirectoryProperty] = []
    /// `X-NC-INVITATION-FORWARDING`; nil means that attendees may.
    var forwarding: String?
    /// `CONFERENCE` lines: the calls of the event.
    var conferences: [DirectoryProperty] = []

    init(times: ICalEventTimes) {
        self.times = times
    }

    /// Nil for a component without a readable start.
    init?(_ component: ICalComponent, displayZone: TimeZone) {
        guard let times = ICalEventTimes(component) else { return nil }
        self.times = times
        title = component.text("SUMMARY") ?? ""
        location = component.text("LOCATION") ?? ""
        notes = component.text("DESCRIPTION") ?? ""
        repetition = EventRepeat(component.recurrence, times: times, displayZone: displayZone)
        status = component.keyword("STATUS")
        visibility = component.keyword("CLASS")
        transparency = component.keyword("TRANSP")
        categories = component.categories
        color = component.text("COLOR")?.lowercased()
        reminders = component.alarms.enumerated().map { EventAlarm(id: $0.offset, alarm: $0.element) }
        attachments = component.attachments
        organizer = component.property("ORGANIZER")
        attendees = component.properties("ATTENDEE")
        forwarding = component.keyword("X-NC-INVITATION-FORWARDING")
        conferences = component.properties("CONFERENCE")
    }

    /// Whether an edit made a difference. The hour behind an all-day event is none.
    func differs(from other: EventDraft) -> Bool {
        var mine = self
        if mine.times.isSameTime(as: other.times) { mine.times = other.times }
        return mine != other
    }

    /// Writes what is different from `original`, or everything when there is none.
    func write(to component: inout ICalComponent, replacing original: EventDraft?, displayZone: TimeZone) {
        let before = original ?? EventDraft(times: times)
        component.setText("SUMMARY", to: title)
        component.setText("LOCATION", to: location)
        component.setText("DESCRIPTION", to: notes)
        if let original {
            times.write(to: &component, replacing: original.times)
        } else {
            times.write(to: &component)
        }
        if repetition != before.repetition {
            component.recurrence = repetition.recurrence(for: times, displayZone: displayZone)
        }
        component.setKeyword("STATUS", to: status)
        component.setKeyword("CLASS", to: visibility)
        component.setKeyword("TRANSP", to: transparency)
        component.categories = categories
        if color != before.color { component.setText("COLOR", to: color) }
        component.attachments = attachments
        if organizer != before.organizer { component.setLines("ORGANIZER", to: organizer.map { [$0] } ?? []) }
        component.setLines("ATTENDEE", to: attendees)
        component.setKeyword("X-NC-INVITATION-FORWARDING", to: forwarding)
        component.setLines("CONFERENCE", to: conferences)
        if reminders != before.reminders {
            let kept = Set(before.reminders.map(\.id))
            component.alarms = reminders.map { reminder in
                kept.contains(reminder.id) && before.reminders.contains(reminder)
                    ? reminder.alarm : reminder.complete(title: title, attendees: attendees)
            }
        }
    }

    /// This edit on another version of the event: what was edited here is kept, and the rest is
    /// `theirs`.
    func rebased(from original: EventDraft, onto theirs: EventDraft) -> EventDraft {
        var result = theirs
        func take<Value: Equatable>(_ field: WritableKeyPath<EventDraft, Value>) {
            if self[keyPath: field] != original[keyPath: field] { result[keyPath: field] = self[keyPath: field] }
        }
        take(\.title)
        take(\.location)
        take(\.notes)
        if !times.isSameTime(as: original.times) { result.times = times }
        take(\.repetition)
        take(\.status)
        take(\.visibility)
        take(\.transparency)
        take(\.categories)
        take(\.color)
        take(\.reminders)
        take(\.attachments)
        take(\.organizer)
        take(\.attendees)
        take(\.forwarding)
        take(\.conferences)
        return result
    }

    // MARK: - People

    var people: [CalendarEvent.Person] {
        attendees.map { CalendarEvent.Person(ICalAttendee(property: $0)) }
    }

    var organizerPerson: CalendarEvent.Person? {
        organizer.map { CalendarEvent.Person(ICalAttendee(property: $0)) }
    }

    /// Everybody on the event who is not one of `own`, in order and once.
    func others(than own: Set<String>) -> [CalendarEvent.Person] {
        var seen = own
        return people.filter { person in
            guard let email = person.email else { return true }
            return seen.insert(email).inserted
        }
    }
}
