// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore

/// What the user chose to see. The web's defaults, until WS-59 puts settings behind them
/// ([ADR-0146](../../../docs/decisions/0146-calendar-preferences-are-local-and-written-through.md)).
nonisolated struct CalendarDisplayOptions: Hashable, Sendable {
    var showsDeclined = true
    var showsTasks = true
    var showsCompletedTasks = true
    /// What is in the calendar's search field. Set by the surface, not a setting.
    var search: CalendarSearchTerms?
}

/// How the calendar is drawn, as far as a setting decides it: the one value WS-59 writes.
nonisolated struct CalendarDisplay: Hashable, Sendable {
    var events = CalendarDisplayOptions()
    var density = CalendarGridConfiguration.Density.thirtyMinutes
    var showsWeekends = true
    var showsWeekNumbers = false
    var limitsEvents = true

    func configuration(_ calendar: Calendar) -> CalendarGridConfiguration {
        CalendarGridConfiguration(
            calendar: calendar, density: density, showsWeekends: showsWeekends, showsWeekNumbers: showsWeekNumbers,
            limitsEvents: limitsEvents)
    }
}

/// Which events, and everything their looks depend on.
nonisolated struct CalendarEventsQuery: Hashable, Sendable {
    /// What is on screen: ``CalendarGridDates/interval(for:containing:)``.
    var interval: DateInterval
    /// Where all-day and floating times are placed.
    var timeZone: TimeZone
    var logins: [CalendarLogin]
    var options = CalendarDisplayOptions()
}

nonisolated struct CalendarEventsSnapshot: Equatable, Sendable {
    var items: [CalendarGridItem] = []
    /// What is behind each item.
    var entries: [CalendarGridItem.ID: CalendarEventEntry] = [:]
    /// The series among them that are not complete.
    var notices: [CalendarSeriesNotice] = []
}

/// Turns mirrored objects into the occurrences of a range, off the main actor.
///
/// One for the app: the panel, the full view and every calendar window ask for overlapping ranges
/// of the same objects. An expansion is kept under the object, its content version
/// ([ADR-0182](../../../docs/decisions/0182-a-calendar-object-counts-its-versions.md)), the zone
/// and the range, so a changed colour, answer address or hidden calendar costs no parsing.
actor CalendarExpander {
    private struct Key: Hashable {
        let objectId: Int64
        let version: Int
        let zone: String
        let interval: DateInterval
    }

    private struct Expansion {
        var events: [CalendarEvent]
        var limit: CalendarSeriesLimit?
        /// The request that used it last.
        var lastUse: Int
    }

    /// Several months of a busy calendar. Past it, what the last few requests did not touch goes.
    private static let capacity = 10_000
    private static let keptRequests = 8

    private var cache: [Key: Expansion] = [:]
    private var request = 0
    /// How often an object was parsed, for the test that the cache is used.
    private(set) var parseCount = 0

    /// Nil when the task was cancelled, which is what a newer request does to the one before.
    func snapshot(of objects: [CalendarObjectRecord], for query: CalendarEventsQuery) -> CalendarEventsSnapshot? {
        request += 1
        let owners = CalendarOwners(query.logins)
        var result = CalendarEventsSnapshot()
        for object in objects {
            if Task.isCancelled { return nil }
            // A calendar that is not in the list belongs to a login that signed out.
            guard let owner = owners[object.calendarId], owner.calendar.isShown,
                object.component != "VTODO" || query.options.showsTasks,
                let expansion = expansion(of: object, in: query)
            else { continue }
            var isVisible = false
            for event in expansion.events {
                let entry = CalendarEventEntry(
                    event: event, calendar: owner.calendar,
                    ownAnswer: Self.answer(in: event, addresses: owner.login.addresses, object: object),
                    isOrganizer: event.details.organizer?.email.map {
                        owner.login.addresses.contains($0.lowercased())
                    } ?? false,
                    limit: expansion.limit,
                    canMove: CalendarEventEntry.canMove(
                        event.details, in: owner.calendar, of: owner.login, limit: expansion.limit))
                guard query.options.shows(entry) else { continue }
                isVisible = true
                result.items.append(entry.item(order: owner.order))
                result.entries[event.id] = entry
            }
            // One that was cut short may be missing from this range altogether, and says so.
            if let limit = expansion.limit, isVisible || limit == .cutShort {
                let title = object.summary.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Untitled event")
                result.notices.append(CalendarSeriesNotice(id: object.id, title: title, limit: limit))
            }
        }
        trim()
        return result
    }

    /// The user's own line in this occurrence. The mirror's column speaks for the series, and is
    /// all there is until the login's addresses are known.
    private static func answer(
        in event: CalendarEvent, addresses: Set<String>, object: CalendarObjectRecord
    ) -> CalendarEvent.Answer? {
        guard !addresses.isEmpty else {
            return .init(object.ownPartstat.map(ICalPartstat.init(rawValue:)))
        }
        return event.details.attendees.first { $0.email.map { addresses.contains($0.lowercased()) } ?? false }?.answer
    }

    private func expansion(of object: CalendarObjectRecord, in query: CalendarEventsQuery) -> Expansion? {
        let key = Key(
            objectId: object.id, version: object.version, zone: query.timeZone.identifier, interval: query.interval)
        if let index = cache.index(forKey: key) {
            cache.values[index].lastUse = request
            return cache.values[index]
        }
        parseCount += 1
        guard let calendar = try? ICalendar.parse(object.ics) else { return nil }
        let expanded = calendar.occurrences(
            in: query.interval.start..<query.interval.end, displayZone: query.timeZone)
        // Every ordinary occurrence of a series has the same component, and reading it again for
        // each of them would be most of the work.
        var details: [String: CalendarEvent.Details] = [:]
        let events = expanded.occurrences.map { occurrence in
            CalendarEvent(occurrence, of: object.id, details: &details)
        }
        let limit: CalendarSeriesLimit? =
            if expanded.unsupportedRule != nil {
                .unsupportedRule
            } else if expanded.isTruncated {
                .cutShort
            } else {
                nil
            }
        let expansion = Expansion(events: events, limit: limit, lastUse: request)
        cache[key] = expansion
        return expansion
    }

    private func trim() {
        guard cache.count > Self.capacity else { return }
        cache = cache.filter { $0.value.lastUse > request - Self.keptRequests }
    }
}

extension CalendarDisplayOptions {
    fileprivate nonisolated func shows(_ entry: CalendarEventEntry) -> Bool {
        if !showsDeclined, entry.ownAnswer == .declined { return false }
        if !showsCompletedTasks, case .task(isCompleted: true, _) = entry.event.details.kind { return false }
        return search.map(entry.event.details.matches) ?? true
    }
}

/// Which login and place in the list each calendar has.
nonisolated struct CalendarOwners {
    typealias Owner = (calendar: CalendarInfo, order: Int, login: CalendarLogin)
    private var owners: [Int64: Owner] = [:]

    init(_ logins: [CalendarLogin]) {
        for login in logins {
            for calendar in login.calendars { owners[calendar.id] = (calendar, owners.count, login) }
        }
    }

    subscript(calendarId: Int64) -> Owner? { owners[calendarId] }
}

extension CalendarEvent.Details {
    /// Title, place, description, organiser and attendees, as on the web.
    nonisolated func matches(_ terms: CalendarSearchTerms) -> Bool { terms.matches(searchedText) }

    fileprivate nonisolated var searchedText: [String?] {
        let people = [organizer].compactMap(\.self) + attendees
        return [title, location, description] + people.flatMap { [$0.name, $0.email] }
    }
}

// MARK: - Outside a range

/// An event found by its text: the date of it to show.
nonisolated struct CalendarEventHit: Identifiable, Hashable, Sendable {
    let entry: CalendarEventEntry
    let order: Int
    let isPast: Bool
    /// How many of the words it has.
    let score: Int

    var id: CalendarGridItem.ID { entry.id }
    var item: CalendarGridItem { entry.item(order: order) }
}

extension CalendarExpander {
    /// The next date of each object that matches, or its last one when all are over. The next ones
    /// first, then the past ones, newest first. Nil when the task was cancelled.
    ///
    /// Tasks without a date are not here; ``UnscheduledTasks`` has those.
    func hits(
        for terms: CalendarSearchTerms, in objects: [CalendarObjectRecord], logins: [CalendarLogin], zone: TimeZone,
        now: Date
    ) -> [CalendarEventHit]? {
        let owners = CalendarOwners(logins)
        var hits: [CalendarEventHit] = []
        for object in objects {
            if Task.isCancelled { return nil }
            guard let owner = owners[object.calendarId], owner.calendar.isShown,
                let events = Self.nearest(object, zone: zone, now: now)
            else { continue }
            // One date of a series can be the only one in that room.
            guard let event = events.first(where: { $0.details.matches(terms) }) ?? events.first else { continue }
            let entry = CalendarEventEntry(
                event: event, calendar: owner.calendar,
                ownAnswer: Self.answer(in: event, addresses: owner.login.addresses, object: object),
                isOrganizer: false, limit: nil)
            hits.append(
                CalendarEventHit(
                    entry: entry, order: owner.order, isPast: event.end <= now,
                    score: terms.count(in: event.details.searchedText)))
        }
        return hits.sorted {
            if $0.isPast != $1.isPast { return $1.isPast }
            let (first, second) = ($0.entry.event.start, $1.entry.event.start)
            if first != second { return $0.isPast ? first > second : first < second }
            return $0.id < $1.id
        }
    }

    /// The coming dates, the nearest first, or the past ones, the latest first.
    private static func nearest(_ object: CalendarObjectRecord, zone: TimeZone, now: Date) -> [CalendarEvent]? {
        guard let first = object.firstStart, let calendar = try? ICalendar.parse(object.ics) else { return nil }
        var details: [String: CalendarEvent.Details] = [:]
        func events(_ range: Range<Date>) -> [CalendarEvent] {
            calendar.occurrences(in: range, displayZone: zone, limit: 500).occurrences.map {
                CalendarEvent($0, of: object.id, details: &details)
            }
        }
        let year: TimeInterval = 366 * 86_400
        let start = Date(timeIntervalSince1970: TimeInterval(first) - 86_400)
        // A birthday is a year away, and what begins in five years is still the next one.
        let coming = events(now..<max(now, start).addingTimeInterval(2 * year)).filter { $0.end > now }
        if !coming.isEmpty { return coming }
        let last = object.lastEnd.map { Date(timeIntervalSince1970: TimeInterval($0) + 86_400) } ?? now
        let from = max(start, last.addingTimeInterval(-2 * year))
        guard from < last else { return nil }
        return events(from..<last).reversed()
    }

    /// Open tasks without a date, by calendar and then by title.
    func unscheduled(_ objects: [CalendarObjectRecord], logins: [CalendarLogin]) -> [UnscheduledTask] {
        let owners = CalendarOwners(logins)
        return objects.compactMap { object -> (order: Int, task: UnscheduledTask)? in
            guard let owner = owners[object.calendarId], owner.calendar.isShown,
                let component = (try? ICalendar.parse(object.ics))?.component(at: nil)
            else { return nil }
            let details = CalendarEvent.Details(component)
            guard case .task(isCompleted: false, _) = details.kind else { return nil }
            let canMove = CalendarEventEntry.canMove(details, in: owner.calendar, of: owner.login)
            return (
                owner.order,
                UnscheduledTask(id: object.id, details: details, calendar: owner.calendar, canMove: canMove)
            )
        }
        .sorted {
            $0.order != $1.order
                ? $0.order < $1.order
                : $0.task.details.title.localizedStandardCompare($1.task.details.title) == .orderedAscending
        }
        .map(\.task)
    }
}

extension CalendarEvent {
    /// A task with one time is given half an hour, as on the web: without a length there would be
    /// no room for its box and title.
    private nonisolated static let taskLength: TimeInterval = 1_800

    fileprivate nonisolated init(
        _ occurrence: ICalOccurrence, of objectId: Int64, details cache: inout [String: Details]
    ) {
        let details: Details
        let series = occurrence.component.name + (occurrence.component.property("UID")?.rawValue ?? "")
        if !occurrence.isOverride, let known = cache[series] {
            details = known
        } else {
            details = Details(occurrence.component)
            if !occurrence.isOverride { cache[series] = details }
        }
        let isPoint = occurrence.start == occurrence.end && details.kind != .event
        self.init(
            // The UID as well, because an object may hold more than one.
            id: "\(objectId)/\(series)/\(occurrence.recurrenceID.rawValue)", objectId: objectId,
            recurrenceID: occurrence.recurrenceID, details: details, start: occurrence.start,
            end: isPoint ? occurrence.start.addingTimeInterval(Self.taskLength) : occurrence.end,
            isAllDay: occurrence.isAllDay, isRecurring: occurrence.isRecurring)
    }
}
