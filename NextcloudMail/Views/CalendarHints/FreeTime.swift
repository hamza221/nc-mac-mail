// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore

/// Where the user has nothing on a working day
/// ([ADR-0246](../../../docs/decisions/0246-free-time-is-a-working-day-without-events.md)).
///
/// Only their own calendars are looked at. What other people have is `AttendeeTimes`.
nonisolated struct FreeTime: Sendable {
    let calendar: Calendar

    /// Hours of the day. Nobody has told us others.
    static let workingHours = 9..<17
    /// Shorter gaps are breaks.
    static let shortest: TimeInterval = 1_800
    /// Meetings start on the quarter hour, also when the one before ran until 10:50.
    private static let step: TimeInterval = 900
    /// How many days ahead a gap is looked for.
    static let reach = 14

    /// The free parts of a day's working hours that are still to come.
    func gaps(on day: Date, busy: [DateInterval], now: Date) -> [DateInterval] {
        guard let opening = hour(Self.workingHours.lowerBound, of: day),
            let closing = hour(Self.workingHours.upperBound, of: day)
        else { return [] }
        var gaps: [DateInterval] = []
        var free = max(opening, now)
        func add(until end: Date) {
            let (start, end) = (Self.up(free), Self.down(min(end, closing)))
            if end.timeIntervalSince(start) >= Self.shortest { gaps.append(DateInterval(start: start, end: end)) }
        }
        for event in busy.sorted(by: { $0.start < $1.start }) where event.end > free && event.start < closing {
            add(until: event.start)
            free = max(free, event.end)
        }
        add(until: closing)
        return gaps
    }

    /// The first free half hour of the coming working days.
    func next(busy: [DateInterval], now: Date) -> DateInterval? {
        for offset in 0..<Self.reach {
            guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { return nil }
            // The weekend is where the user's region has it.
            if calendar.isDateInWeekend(day) { continue }
            if let gap = gaps(on: day, busy: busy, now: now).first {
                return DateInterval(start: gap.start, duration: Self.shortest)
            }
        }
        return nil
    }

    private func hour(_ hour: Int, of day: Date) -> Date? {
        calendar.date(bySettingHour: hour, minute: 0, second: 0, of: calendar.startOfDay(for: day))
    }

    private static func up(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / step).rounded(.up) * step)
    }

    private static func down(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / step).rounded(.down) * step)
    }
}

extension CalendarShell {
    /// When the user is busy, in every login, by the rule of ADR-0216. Nil when the mirror could not be
    /// read, which is not the same as free.
    func busyTimes(in interval: DateInterval) async -> [DateInterval]? {
        let range = Int64(interval.start.timeIntervalSince1970)..<Int64(interval.end.timeIntervalSince1970.rounded(.up))
        let query = CalendarEventsQuery(interval: interval, timeZone: clock.timeZone, logins: catalog.logins)
        guard let objects = try? await store.calendarObjects(overlapping: range),
            let snapshot = await expander.snapshot(of: objects, for: query)
        else { return nil }
        return snapshot.busyTimes
    }

    /// "Plan Time for This Message": the editor at the next free half hour, with the message's title and
    /// link. Nobody is invited, because it is time for oneself.
    func planTime(for messageId: Int64) async {
        guard let editor else { return }
        let now = clock.now
        let start = clock.calendar.startOfDay(for: now)
        let end = clock.calendar.date(byAdding: .day, value: FreeTime.reach + 1, to: start) ?? now
        guard let busy = await busyTimes(in: DateInterval(start: start, end: end)) else { return }
        let gap = FreeTime(calendar: clock.calendar).next(busy: busy, now: now)
        guard
            var seed = await MessageEventSeed.seed(
                messageId: messageId, in: store,
                at: gap.map { CalendarGridRange(start: $0.start, end: $0.end, isAllDay: false) }, now: now,
                timeZone: clock.timeZone)
        else { return }
        seed.attendees = []
        editor.edit(.new(seed))
    }
}

extension CalendarEventsSnapshot {
    nonisolated var busyTimes: [DateInterval] {
        entries.values.filter { CalendarBusy.isBusy($0) && $0.event.end > $0.event.start }
            .map { DateInterval(start: $0.event.start, end: $0.event.end) }
    }
}
