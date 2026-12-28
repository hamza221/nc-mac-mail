// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// Where one day's part of a timed event goes on the time axis.
nonisolated struct TimeGridPlacement: Hashable, Sendable, Identifiable {
    struct ID: Hashable, Sendable {
        let item: CalendarGridItem.ID
        let day: Int
    }

    let item: CalendarGridItem
    /// Index into the days that were laid out.
    let day: Int
    /// Wall-clock minutes after midnight.
    let startMinute: Double
    let endMinute: Double
    /// The leading column it starts in, of `columnCount`, and how many it covers.
    var column = 0
    var columnSpan = 1
    var columnCount = 1
    /// It started on an earlier day, or goes on into a later one.
    let continuesBefore: Bool
    let continuesAfter: Bool

    var id: ID { ID(item: item.id, day: day) }
}

/// Puts timed events into days and columns. Pure, so every awkward calendar is a unit test.
nonisolated enum TimeGridLayout {
    /// Whether an item belongs on the time axis. Timed events of a day or more go with the
    /// all-day bars: a three-day conference drawn as three full columns would halve everything
    /// else on those days.
    static func isOnTimeAxis(_ item: CalendarGridItem) -> Bool {
        !item.isAllDay && item.end.timeIntervalSince(item.start) < 86_400
    }

    /// - Parameter minimumMinutes: The shortest an event is drawn, so that a five-minute event is
    ///   still a target. Overlap is decided on what is drawn, or two short events a few minutes
    ///   apart would cover each other.
    static func placements(
        of items: [CalendarGridItem], on days: [CalendarGridDay], calendar: Calendar, minimumMinutes: Double
    ) -> [TimeGridPlacement] {
        let clock = CalendarGridClock(calendar: calendar)
        var perDay = Array(repeating: [TimeGridPlacement](), count: days.count)
        for item in items where isOnTimeAxis(item) {
            for (index, day) in days.enumerated() where day.intersects(item.start, item.end) {
                let start = clock.minute(of: item.start, in: day)
                var end = item.end <= item.start ? start : clock.minute(of: item.end, in: day)
                // When clocks go back an event can end at an earlier wall-clock time than it
                // started; its real length is then all there is to draw.
                if end < start { end = start + item.end.timeIntervalSince(item.start) / 60 }
                end = max(end, start + minimumMinutes)
                // Against the bottom edge there is no room below, so it grows upwards.
                let limit = Double(CalendarGridClock.minutesPerDay)
                perDay[index].append(
                    TimeGridPlacement(
                        item: item, day: index,
                        startMinute: end > limit ? max(0, min(start, limit - minimumMinutes)) : start,
                        endMinute: min(end, limit),
                        continuesBefore: item.start < day.start, continuesAfter: item.end > day.end))
            }
        }
        return perDay.flatMap(columns)
    }

    /// Splits one day into groups that overlap, directly or through each other, and gives each
    /// group as many columns as it needs.
    private static func columns(_ day: [TimeGridPlacement]) -> [TimeGridPlacement] {
        let sorted = day.sorted {
            if $0.startMinute != $1.startMinute { return $0.startMinute < $1.startMinute }
            if $0.endMinute != $1.endMinute { return $0.endMinute > $1.endMinute }
            return CalendarGridItem.precedes($0.item, $1.item)
        }
        var result: [TimeGridPlacement] = []
        result.reserveCapacity(sorted.count)
        var group: [TimeGridPlacement] = []
        var groupEnd = -Double.infinity
        /// The minute each column is taken until.
        var taken: [Double] = []

        func finishGroup() {
            for index in group.indices {
                group[index].columnCount = taken.count
                group[index].columnSpan = freeSpan(of: group[index], in: group, columnCount: taken.count)
            }
            result += group
            group.removeAll(keepingCapacity: true)
            taken.removeAll(keepingCapacity: true)
        }

        for var placement in sorted {
            if placement.startMinute >= groupEnd { finishGroup() }
            if let free = taken.firstIndex(where: { $0 <= placement.startMinute }) {
                placement.column = free
                taken[free] = placement.endMinute
            } else {
                placement.column = taken.count
                taken.append(placement.endMinute)
            }
            groupEnd = group.isEmpty ? placement.endMinute : max(groupEnd, placement.endMinute)
            group.append(placement)
        }
        finishGroup()
        return result
    }

    /// How far an event can widen before it meets another that shares its time.
    private static func freeSpan(
        of placement: TimeGridPlacement, in group: [TimeGridPlacement], columnCount: Int
    ) -> Int {
        var limit = columnCount
        for other in group
        where other.column > placement.column && other.column < limit
            && other.startMinute < placement.endMinute && placement.startMinute < other.endMinute
        {
            limit = other.column
        }
        return limit - placement.column
    }
}
