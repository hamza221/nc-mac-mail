// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore

/// "This event, at that time": what a drag, a pulled end or a task dropped on the grid asks for.
///
/// A value and nothing from the grid, so that redoing it later starts from the object as it is then.
nonisolated struct CalendarTimeRequest: Hashable, Sendable {
    enum Verb: Hashable, Sendable {
        case move
        case resize
        /// A task that had no date.
        case schedule
    }

    let verb: Verb
    let objectId: Int64
    /// Nil for a task without a date, which has no occurrence to name.
    let recurrenceID: ICalRecurrenceID?
    let calendar: CalendarInfo
    let title: String
    let start: Date
    /// Nil keeps the length as it is written, which a drag that only moves does.
    let end: Date?
    let isAllDay: Bool
    /// What the grid drew, to say in words.
    let range: CalendarGridRange

    init(_ entry: CalendarEventEntry, title: String, to range: CalendarGridRange, isResize: Bool) {
        verb = isResize ? .resize : .move
        objectId = entry.event.objectId
        recurrenceID = entry.event.recurrenceID
        calendar = entry.calendar
        self.title = title
        start = range.start
        // Dropped among the all-day events it is a day long, and back on the axis an hour.
        end = isResize || range.isAllDay != entry.event.isAllDay ? range.end : nil
        isAllDay = range.isAllDay
        self.range = range
    }

    init(_ task: UnscheduledTask, title: String, at range: CalendarGridRange) {
        verb = .schedule
        objectId = task.id
        recurrenceID = nil
        calendar = task.calendar
        self.title = title
        start = range.start
        end = nil
        isAllDay = range.isAllDay
        self.range = range
    }
}

/// A request put onto the event as the mirror has it: what can be asked, who hears of it, and the
/// edit to queue. Pure, so that every drag is tested as the ``ICalEdit`` it becomes.
nonisolated struct CalendarTimePlan: Sendable {
    let object: ICalendar
    let edited: ICalComponent
    let recurrenceID: ICalRecurrenceID?
    /// How much of the series can be changed. Empty: a repetition that a drag cannot change.
    let scopes: [ICalScope]
    let isRecurring: Bool

    /// Throws ``CalendarWriteError/noSuchObject`` when the date is not there any more.
    init(_ request: CalendarTimeRequest, ics: String, displayZone: TimeZone) throws {
        guard let object = try? ICalendar.parse(ics), let component = object.component(at: request.recurrenceID)
        else { throw CalendarWriteErrors.gone }
        self.object = object
        recurrenceID = request.recurrenceID
        edited = object.retimed(
            component, start: request.start, end: request.end, isAllDay: request.isAllDay, displayZone: displayZone)
        scopes = object.scopes(forMoving: request.recurrenceID, to: edited)
        isRecurring = object.scopes(for: request.recurrenceID) != [.occurrence]
    }

    func edit(_ scope: ICalScope, now: Date = .now) throws -> ICalEdit {
        try object.moving(recurrenceID, to: edited, scope: scope, timestamp: now)
    }

    /// Whether the event is where it is in `other`, whatever else is different.
    func hasTime(of other: ICalendar) -> Bool {
        func time(_ calendar: ICalendar) -> [String]? {
            calendar.component(at: recurrenceID).map { component in
                ["DTSTART", "DTEND", "DURATION", "DUE"].flatMap { component.properties($0).map(\.serializedLine) }
            }
        }
        return time(object) == time(other)
    }

    /// Whom the server will write to: everybody invited but the organiser and the user.
    ///
    /// Nobody when all of it is over (`IMipPlugin::schedule`), and nobody whom the organiser's client
    /// writes to itself (`SCHEDULE-AGENT`, RFC 6638 §7.1).
    func people(own: Set<String>, now: Date) -> [String] {
        let event = ICalEvent(component: edited)
        guard let organizer = event.organizer, !isOver(at: now) else { return [] }
        return event.attendees.compactMap { person in
            guard let email = person.email, email != organizer.email, !own.contains(email) else { return nil }
            let agent = person.property.parameter("SCHEDULE-AGENT")?.values.first?.uppercased()
            guard agent == nil || agent == "SERVER" else { return nil }
            return person.commonName ?? email
        }
    }

    private func isOver(at now: Date) -> Bool {
        var after = object
        // One date is only one of the object's; the server looks at the last of them.
        if !isRecurring { after.root.components = object.timezones + [edited] }
        guard let bounds = after.bounds(), let last = bounds.lastEnd else { return false }
        return last < now
    }
}

/// The one error of the plan, spelled without importing the queue everywhere a plan is used.
nonisolated enum CalendarWriteErrors: Error, Equatable {
    case gone
    /// The login the calendar belongs to is not running.
    case notConnected
    case cannotFollow
}

/// Undoing on the event as it is now: the old text back, numbered after the one it replaces.
nonisolated enum CalendarRestoring {
    /// `before` with the `SEQUENCE` of every part that differs above anything in `after`. An
    /// attendee's client drops an update that is numbered lower than what it has (RFC 5546 §2.1.4).
    static func restored(_ before: ICalendar, over after: ICalendar, now: Date = .now) -> ICalendar {
        let last = after.root.components.compactMap { $0.property("SEQUENCE").flatMap { Int($0.rawValue) } }.max() ?? 0
        let isRewritten = after.root.components.count != before.root.components.count
        var result = before
        for index in result.root.components.indices {
            let component = result.root.components[index]
            guard component.name.uppercased() != "VTIMEZONE", isRewritten || !after.root.components.contains(component)
            else { continue }
            let stamp = ICalDateTime.utc(now).raw
            result.root.components[index].setProperty("SEQUENCE", to: String(last + 1))
            result.root.components[index].setProperty("DTSTAMP", to: stamp)
            result.root.components[index].setProperty("LAST-MODIFIED", to: stamp)
        }
        return result
    }
}
