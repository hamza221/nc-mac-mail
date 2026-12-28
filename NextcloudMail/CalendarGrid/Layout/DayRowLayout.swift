// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// Where an item goes in a row of days: a week of a month, or the all-day area.
nonisolated struct DayRowPlacement: Hashable, Sendable, Identifiable {
    let item: CalendarGridItem
    /// Indices into the row's days, both included.
    let firstDay: Int
    let lastDay: Int
    var lane = 0
    let continuesBefore: Bool
    let continuesAfter: Bool

    var id: CalendarGridItem.ID { item.id }
    var days: ClosedRange<Int> { firstDay...lastDay }
}

/// One laid-out row.
nonisolated struct DayRowLayout: Hashable, Sendable {
    /// What fits, in reading order.
    let visible: [DayRowPlacement]
    /// Events left out, per day: the N of "+N more".
    let hiddenCounts: [Int]
    /// Lanes the row draws, a "+N more" line included.
    let laneCount: Int
    let dayCount: Int
    /// Everything that touches each day, shown or not, in reading order.
    private let itemsByDay: [[CalendarGridItem]]

    func items(onDay index: Int) -> [CalendarGridItem] {
        itemsByDay.indices.contains(index) ? itemsByDay[index] : []
    }

    /// - Parameter maximumLanes: Lanes that fit, or nil for no limit. A day with more events
    ///   than that gives its last lane to "+N more".
    init(items: [CalendarGridItem], days: [CalendarGridDay], maximumLanes: Int?) {
        dayCount = days.count
        let placements = Self.lanes(Self.spans(of: items, over: days), dayCount: days.count)

        var byDay = Array(repeating: [CalendarGridItem](), count: days.count)
        for placement in placements {
            for day in placement.days { byDay[day].append(placement.item) }
        }
        itemsByDay = byDay.map { $0.sorted(by: CalendarGridItem.precedes) }

        let lanes = (placements.map(\.lane).max() ?? -1) + 1
        guard let maximumLanes, lanes > maximumLanes else {
            visible = placements
            hiddenCounts = Array(repeating: 0, count: days.count)
            laneCount = lanes
            return
        }

        // Hiding a bar because one of its days is full leaves a "+1" on its other days, which may
        // push a bar out there in turn, so this repeats until nothing more is pushed out. Limits
        // only ever go down, once per day, so it ends.
        var limits = Array(repeating: maximumLanes, count: days.count)
        var shown = placements
        var hidden: [DayRowPlacement] = []
        while true {
            shown = []
            hidden = []
            for placement in placements {
                if placement.days.allSatisfy({ placement.lane < limits[$0] }) {
                    shown.append(placement)
                } else {
                    hidden.append(placement)
                }
            }
            var changed = false
            for placement in hidden {
                for day in placement.days where limits[day] == maximumLanes {
                    limits[day] = max(0, maximumLanes - 1)
                    changed = changed || maximumLanes > 0
                }
            }
            if !changed { break }
        }
        var counts = Array(repeating: 0, count: days.count)
        for placement in hidden {
            for day in placement.days { counts[day] += 1 }
        }
        visible = shown
        hiddenCounts = counts
        laneCount = maximumLanes
    }

    /// Clips every item to the row. Hidden weekend days are simply not in `days`, so an item
    /// that only touches those disappears and one that spans them stays one bar.
    private static func spans(of items: [CalendarGridItem], over days: [CalendarGridDay]) -> [DayRowPlacement] {
        guard let rowStart = days.first?.start, let rowEnd = days.last?.end else { return [] }
        return items.compactMap { item in
            guard item.start < rowEnd, item.end > rowStart || item.start >= rowStart,
                let first = days.firstIndex(where: { $0.intersects(item.start, item.end) }),
                let last = days.lastIndex(where: { $0.intersects(item.start, item.end) })
            else { return nil }
            return DayRowPlacement(
                item: item, firstDay: first, lastDay: last,
                continuesBefore: item.start < days[first].start, continuesAfter: item.end > days[last].end)
        }
    }

    /// First free lane, longest bars first so that they line up at the top across their days.
    private static func lanes(_ placements: [DayRowPlacement], dayCount: Int) -> [DayRowPlacement] {
        let sorted = placements.sorted {
            if $0.firstDay != $1.firstDay { return $0.firstDay < $1.firstDay }
            let first = $0.lastDay - $0.firstDay
            let second = $1.lastDay - $1.firstDay
            if first != second { return first > second }
            // One day: bars above the timed events.
            if $0.item.isAllDay, $1.item.isAllDay, $0.item.calendarOrder != $1.item.calendarOrder {
                return $0.item.calendarOrder < $1.item.calendarOrder
            }
            return CalendarGridItem.precedes($0.item, $1.item)
        }
        /// Per lane, the first day still free.
        var freeFrom: [Int] = []
        return sorted.map { placement in
            var placed = placement
            if let lane = freeFrom.firstIndex(where: { $0 <= placement.firstDay }) {
                placed.lane = lane
                freeFrom[lane] = placement.lastDay + 1
            } else {
                placed.lane = freeFrom.count
                freeFrom.append(placement.lastDay + 1)
            }
            return placed
        }
    }
}
