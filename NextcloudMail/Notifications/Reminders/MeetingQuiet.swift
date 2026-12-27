// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore

/// Whether the user is in a meeting, for banners that can wait
/// ([ADR-0221](../../../docs/decisions/0221-only-a-meeting-you-are-in-holds-mail-back.md)).
@MainActor
struct MeetingQuiet {
    let store: MailStore
    let catalog: CalendarCatalog
    let settings: CalendarAlertSettings
    var now: @MainActor () -> Date = { .now }
    var timeZone: @MainActor () -> TimeZone = { .current }

    /// When the running event ends, or nil when there is none or the option is off.
    func busyUntil() async -> Date? {
        guard settings.isQuietDuringMeetings else { return nil }
        let now = now()
        let second = Int64(now.timeIntervalSince1970)
        guard let objects = try? await store.calendarObjects(overlapping: second..<second + 1) else { return nil }
        let logins = catalog.logins
        var free: Set<Int64> = []
        for loginId in Set(logins.flatMap(\.calendars).map(\.loginId)) {
            let calendars = (try? await store.calendars(loginId: loginId)) ?? []
            free.formUnion(calendars.filter(\.isTransparent).compactMap(\.id))
        }
        // An expander of its own: every question is about another second, which is no use to keep.
        let snapshot = await CalendarExpander().snapshot(
            of: objects,
            for: CalendarEventsQuery(
                interval: DateInterval(start: now, duration: 1), timeZone: timeZone(), logins: logins))
        return snapshot?.entries.values
            .filter { !free.contains($0.calendar.id) && Self.isMeeting($0, at: now) }
            .map(\.event.end).max()
    }

    static func isMeeting(_ entry: CalendarEventEntry, at now: Date) -> Bool {
        let event = entry.event
        guard event.details.kind == .event, event.details.status == .confirmed, !event.details.isFree,
            !event.isAllDay, event.start <= now, event.end > now,
            // "Conference, Monday to Wednesday" is not a meeting.
            event.end.timeIntervalSince(event.start) < 86_400
        else { return false }
        switch entry.ownAnswer {
        case .accepted: return true
        // Nobody asked: it is the user's if the calendar is.
        case nil: return entry.isOrganizer || entry.calendar.group == .own
        case .tentative, .declined, .needsAction: return false
        }
    }
}
