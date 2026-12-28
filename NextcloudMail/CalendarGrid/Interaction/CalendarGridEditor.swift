// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// A place in the grid: a day, and a wall-clock minute when it is on a time axis.
nonisolated struct CalendarGridSlot: Hashable, Sendable {
    /// Midnight of the day.
    var day: Date
    /// Nil for the all-day area and for views made of whole days.
    var minute: Double?

    func isBefore(_ other: Self) -> Bool {
        day == other.day ? (minute ?? 0) < (other.minute ?? 0) : day < other.day
    }
}

nonisolated enum CalendarGridItemEdge: Hashable, Sendable {
    case start
    case end
}

/// Turns what the pointer or keyboard did into a new range. Pure: the calendar arithmetic a
/// drag needs is where a day of 23 hours goes wrong, so it is tested without a view.
nonisolated struct CalendarGridEditor: Sendable {
    /// What a click or a drop makes when nothing says how long.
    static let defaultMinutes = 60

    let calendar: Calendar
    /// Minutes a drag snaps to.
    let step: Int
    private let clock: CalendarGridClock

    init(calendar: Calendar, step: Int) {
        self.calendar = calendar
        self.step = step
        clock = CalendarGridClock(calendar: calendar)
    }

    /// The step the slot is in, or the whole day.
    func range(at slot: CalendarGridSlot) -> CalendarGridRange { created(from: slot, to: slot) }

    /// What a double-click or a drop at the slot covers.
    func defaultRange(at slot: CalendarGridSlot) -> CalendarGridRange {
        guard let minute = slot.minute else { return allDay(from: slot.day, to: slot.day) }
        let start = clock.date(minute: snappedDown(minute), on: slot.day)
        return timed(start, start.addingTimeInterval(Double(Self.defaultMinutes) * 60))
    }

    /// The range between two slots, in either order. It stays what it started as: a drag that
    /// begins on the axis does not turn all-day by wandering above midnight.
    func created(from origin: CalendarGridSlot, to current: CalendarGridSlot) -> CalendarGridRange {
        guard let originMinute = origin.minute else {
            return allDay(from: min(origin.day, current.day), to: max(origin.day, current.day))
        }
        let from = CalendarGridSlot(day: origin.day, minute: originMinute)
        let to = CalendarGridSlot(day: current.day, minute: current.minute ?? 0)
        let (first, last) = to.isBefore(from) ? (to, from) : (from, to)
        let start = clock.date(minute: snappedDown(first.minute ?? 0), on: first.day)
        let end = clock.date(minute: snappedDown(last.minute ?? 0) + step, on: last.day)
        // Two wall-clock times around a skipped hour can name the same instant.
        return timed(start, max(end, start.addingTimeInterval(Double(step) * 60)))
    }

    func moved(
        _ item: CalendarGridItem, from origin: CalendarGridSlot, to current: CalendarGridSlot
    ) -> CalendarGridRange {
        switch (origin.minute, current.minute) {
        case (let from?, let to?):
            let startDay = calendar.startOfDay(for: item.start)
            let minute = wallMinute(of: item.start, on: startDay) + snapped(to - from)
            let day = calendar.date(byAdding: .day, value: days(from: origin, to: current), to: startDay) ?? startDay
            let start = clock.date(minute: minute, on: day)
            // Elapsed time, not wall-clock: a one-hour meeting stays one hour when it is moved
            // onto the night the clocks change.
            return timed(start, start.addingTimeInterval(item.end.timeIntervalSince(item.start)))
        case (nil, _?) where item.isAllDay && item.canChangeAllDay:
            return defaultRange(at: current)
        case (_?, nil) where !item.isAllDay && item.canChangeAllDay:
            return allDay(from: current.day, to: current.day)
        default:
            // Whole days: a bar, a month cell, or an item that has to stay what it is.
            let count = days(from: origin, to: current)
            return CalendarGridRange(
                start: adding(count, to: item.start), end: adding(count, to: item.end), isAllDay: item.isAllDay)
        }
    }

    func resized(
        _ item: CalendarGridItem, edge: CalendarGridItemEdge, from origin: CalendarGridSlot,
        to current: CalendarGridSlot
    ) -> CalendarGridRange {
        let old = edge == .start ? item.start : item.end
        var new: Date
        if let from = origin.minute {
            let day = calendar.startOfDay(for: old)
            let target = calendar.date(byAdding: .day, value: days(from: origin, to: current), to: day) ?? day
            new = clock.date(
                minute: wallMinute(of: old, on: day) + snapped((current.minute ?? 0) - from), on: target)
        } else {
            new = adding(days(from: origin, to: current), to: old)
        }
        var range = item.range
        switch edge {
        case .start:
            let latest = item.isAllDay ? adding(-1, to: item.end) : item.end.addingTimeInterval(-Double(step) * 60)
            new = min(new, latest)
            range.start = new
        case .end:
            let earliest = item.isAllDay ? adding(1, to: item.start) : item.start.addingTimeInterval(Double(step) * 60)
            new = max(new, earliest)
            range.end = new
        }
        return range
    }

    // MARK: Pieces

    private func allDay(from first: Date, to last: Date) -> CalendarGridRange {
        CalendarGridRange(start: calendar.startOfDay(for: first), end: adding(1, to: last), isAllDay: true)
    }

    private func timed(_ start: Date, _ end: Date) -> CalendarGridRange {
        CalendarGridRange(start: start, end: end, isAllDay: false)
    }

    private func adding(_ days: Int, to date: Date) -> Date {
        calendar.date(byAdding: .day, value: days, to: date) ?? date
    }

    private func days(from origin: CalendarGridSlot, to current: CalendarGridSlot) -> Int {
        calendar.dateComponents([.day], from: origin.day, to: current.day).day ?? 0
    }

    private func wallMinute(of date: Date, on day: Date) -> Int {
        Int(clock.minute(of: date, in: CalendarGridDay(containing: day, calendar: calendar)))
    }

    private func snapped(_ minutes: Double) -> Int { Int((minutes / Double(step)).rounded()) * step }

    private func snappedDown(_ minute: Double) -> Int {
        // The last pixel of the axis is minute 1,440, which is already tomorrow.
        min(Int(minute / Double(step)) * step, CalendarGridClock.minutesPerDay - step)
    }
}
