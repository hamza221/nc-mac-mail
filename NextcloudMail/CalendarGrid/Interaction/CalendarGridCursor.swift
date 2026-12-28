// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// The keyboard cursor: where a range was started and where it has been extended to.
nonisolated struct CalendarGridCursor: Hashable, Sendable {
    /// In reading order, so "forward" is the right arrow only where text runs that way.
    enum Direction: Hashable, Sendable {
        case up
        case down
        case backward
        case forward
    }

    var anchor: CalendarGridSlot
    var head: CalendarGridSlot

    init(at slot: CalendarGridSlot) {
        anchor = slot
        head = slot
    }

    /// Picks a range up again, for instance one the caller selected.
    init(range: CalendarGridRange, dayOnly: Bool, step: Int, calendar: Calendar) {
        let clock = CalendarGridClock(calendar: calendar)
        func slot(_ date: Date) -> CalendarGridSlot {
            let day = CalendarGridDay(containing: date, calendar: calendar)
            return CalendarGridSlot(
                day: day.start, minute: range.isAllDay || dayOnly ? nil : clock.minute(of: date, in: day))
        }
        anchor = slot(range.start)
        let last =
            range.isAllDay || dayOnly
            ? range.end.addingTimeInterval(-1)
            : range.end.addingTimeInterval(-Double(step) * 60)
        head = slot(max(range.start, last))
    }

    /// - Parameter dayOnly: The view is made of whole days, so up and down are a week.
    func moved(
        _ direction: Direction, extending: Bool, dayOnly: Bool, step: Int, dates: CalendarGridDates
    ) -> Self {
        var next = head
        switch direction {
        case .backward: next.day = dates.day(head.day, movedBy: -1, skippingHidden: true)
        case .forward: next.day = dates.day(head.day, movedBy: 1, skippingHidden: true)
        case .up where dayOnly: next.day = dates.day(head.day, movedBy: -7, skippingHidden: false)
        case .down where dayOnly: next.day = dates.day(head.day, movedBy: 7, skippingHidden: false)
        case .up:
            guard let minute = head.minute else { break }
            // Above midnight is the all-day area, but a range on the axis stays on the axis.
            if minute >= Double(step) { next.minute = minute - Double(step) } else if !extending { next.minute = nil }
        case .down:
            let last = Double(CalendarGridClock.minutesPerDay - step)
            if let minute = head.minute {
                next.minute = min(minute + Double(step), last)
            } else if !extending {
                next.minute = 0
            }
        }
        var cursor = self
        cursor.head = next
        if !extending { cursor.anchor = next }
        return cursor
    }
}

/// The order Tab and VoiceOver go through the events of a view.
nonisolated enum CalendarGridOrder {
    /// By visible day, and within a day all-day events first, then by start.
    static func items(_ items: [CalendarGridItem], in interval: DateInterval, calendar: Calendar) -> [CalendarGridItem]
    {
        items
            .filter { $0.start < interval.end && ($0.end > interval.start || $0.start >= interval.start) }
            .map { (day: calendar.startOfDay(for: max($0.start, interval.start)), item: $0) }
            .sorted { $0.day == $1.day ? CalendarGridItem.precedes($0.item, $1.item) : $0.day < $1.day }
            .map(\.item)
    }
}
