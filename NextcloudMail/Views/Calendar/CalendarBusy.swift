// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore

/// An event the user already has at some time.
nonisolated struct CalendarClash: Hashable, Sendable {
    let title: String
    let start: Date
    let end: Date
}

/// When the user is busy, in any login, as the server would tell somebody who asks
/// ([ADR-0216](../../../docs/decisions/0216-busy-is-what-the-server-calls-busy.md)).
nonisolated enum CalendarBusy {
    /// Hidden calendars are not here to ask about: the mirror's query leaves them out.
    static func isBusy(_ entry: CalendarEventEntry) -> Bool {
        let details = entry.event.details
        guard details.kind == .event, details.status != .cancelled, !details.isFree, entry.ownAnswer != .declined,
            !entry.calendar.isTransparent
        else { return false }
        switch entry.calendar.group {
        case .own, .shared: return true
        case .delegated, .subscription: return false
        }
    }

    /// What the user has at each of the times, by start.
    ///
    /// - Parameter ignoring: objects that are the event itself, in whichever calendar.
    static func clashes(
        at times: [DateInterval], in entries: some Collection<CalendarEventEntry>, ignoring: Set<Int64> = []
    ) -> [[CalendarClash]] {
        let busy = entries.filter { !ignoring.contains($0.event.objectId) && isBusy($0) }.map(\.event)
        return times.map { time in
            // Two calendars can have the same event: it is in the way once.
            let clashes = Set(
                busy.filter { overlaps($0, time) }.map { event in
                    let title = event.details.title.isEmpty ? String(localized: "Untitled event") : event.details.title
                    return CalendarClash(title: title, start: event.start, end: event.end)
                })
            return clashes.sorted { ($0.start, $0.title) < ($1.start, $1.title) }
        }
    }

    /// Ending when the other begins is no overlap. Something without a length is in the way of what
    /// it happens in.
    private static func overlaps(_ event: CalendarEvent, _ time: DateInterval) -> Bool {
        if event.start == event.end { return event.start >= time.start && event.start < time.end }
        if time.duration == 0 { return time.start >= event.start && time.start < event.end }
        return event.start < time.end && event.end > time.start
    }
}

/// Which times to ask about, and everything the answer depends on.
nonisolated struct CalendarBusyQuery: Hashable, Sendable {
    var times: [DateInterval]
    /// The event that is being asked for.
    var uid: String?
    var logins: [CalendarLogin]
    var timeZone: TimeZone

    /// Nil when there is nothing to ask.
    var interval: DateInterval? {
        guard let start = times.map(\.start).min(), let end = times.map(\.end).max() else { return nil }
        return DateInterval(start: start, end: max(end, start.addingTimeInterval(1)))
    }
}

extension CalendarShell {
    /// Follows what the user has at some times until the task is cancelled. Each answer is complete:
    /// nothing is said before the first one, because "free" and "not read yet" are different.
    func followBusy(_ query: CalendarBusyQuery, _ apply: ([[CalendarClash]]) -> Void) async {
        guard let interval = query.interval else { return }
        let range = Int64(interval.start.timeIntervalSince1970)..<Int64(interval.end.timeIntervalSince1970.rounded(.up))
        do {
            for try await objects in store.observeCalendarObjects(overlapping: range) {
                let events = CalendarEventsQuery(interval: interval, timeZone: query.timeZone, logins: query.logins)
                guard let snapshot = await expander.snapshot(of: objects, for: events) else { return }
                let ignoring = Set(objects.filter { $0.uid != nil && $0.uid == query.uid }.map(\.id))
                apply(CalendarBusy.clashes(at: query.times, in: snapshot.entries.values, ignoring: ignoring))
            }
        } catch {
            calendarLog.error("busy observation stopped: \(RenderFailure.label(error), privacy: .public)")
        }
    }
}
