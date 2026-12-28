// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import CoreGraphics
import Foundation

/// What is under a point.
nonisolated enum CalendarGridHit: Hashable, Sendable {
    case item(CalendarGridItem, edge: CalendarGridItemEdge?)
    case slot(CalendarGridSlot)
    case nothing
}

/// The measured half of a view: from points to days and events.
///
/// Every surface answers from numbers rather than from the view tree, so one gesture on the
/// whole view serves clicks, all drags and drops, and hit testing is testable. Points are
/// measured from the leading edge; the caller flips them in a right-to-left layout, because
/// gestures report from the left whatever the layout direction.
nonisolated protocol CalendarGridSurface: Sendable {
    func hit(at point: CGPoint) -> CalendarGridHit
    /// The nearest slot, also from outside the surface: a drag that leaves the grid keeps going.
    func nearestSlot(to point: CGPoint) -> CalendarGridSlot?
}

/// The columns of a day or week, with the all-day area above them.
nonisolated struct TimeGridSurface: CalendarGridSurface {
    /// How close to an end of an event a drag resizes it. Capped at a quarter of the event, or
    /// a short one could not be moved.
    static let edgeReach: CGFloat = 6
    /// Between the top of the all-day area and its first bar.
    static let allDayInset: CGFloat = 2

    let days: [CalendarGridDay]
    /// Leading space taken by the hours.
    let gutter: CGFloat
    let width: CGFloat
    let allDayHeight: CGFloat
    let laneHeight: CGFloat
    let hourHeight: CGFloat
    /// How far the axis has scrolled.
    let scrollOffset: CGFloat
    let placements: [TimeGridPlacement]
    let allDay: DayRowLayout

    var dayWidth: CGFloat { days.isEmpty ? 0 : max(0, width - gutter) / CGFloat(days.count) }

    /// The event's frame on the axis, measured from the first column and from midnight.
    static func frame(of placement: TimeGridPlacement, dayWidth: CGFloat, hourHeight: CGFloat) -> CGRect {
        // A strip at the end of the day stays free, so there is somewhere to start a drag on a
        // day that is full. The web client leaves the same.
        let usable = dayWidth * 0.95
        let column = usable / CGFloat(placement.columnCount)
        return CGRect(
            x: CGFloat(placement.day) * dayWidth + CGFloat(placement.column) * column,
            y: placement.startMinute / 60 * hourHeight,
            width: CGFloat(placement.columnSpan) * column,
            height: (placement.endMinute - placement.startMinute) / 60 * hourHeight)
    }

    func hit(at point: CGPoint) -> CalendarGridHit {
        guard point.x >= gutter, point.x <= width, let slot = nearestSlot(to: point) else { return .nothing }
        let x = point.x - gutter
        guard slot.minute != nil else {
            return DayRowSurface.hit(
                x: x, lane: Int(max(0, point.y - Self.allDayInset) / laneHeight), dayWidth: dayWidth, in: allDay)
                ?? .slot(slot)
        }
        let onAxis = CGPoint(x: x, y: point.y - allDayHeight + scrollOffset)
        for placement in placements.reversed() {
            let frame = Self.frame(of: placement, dayWidth: dayWidth, hourHeight: hourHeight)
            guard frame.contains(onAxis) else { continue }
            guard placement.item.canMove else { return .item(placement.item, edge: nil) }
            let reach = min(Self.edgeReach, frame.height / 4)
            if !placement.continuesBefore, onAxis.y < frame.minY + reach { return .item(placement.item, edge: .start) }
            if !placement.continuesAfter, onAxis.y > frame.maxY - reach { return .item(placement.item, edge: .end) }
            return .item(placement.item, edge: nil)
        }
        return .slot(slot)
    }

    func nearestSlot(to point: CGPoint) -> CalendarGridSlot? {
        guard !days.isEmpty, dayWidth > 0 else { return nil }
        let index = min(max(Int((point.x - gutter) / dayWidth), 0), days.count - 1)
        guard point.y >= allDayHeight else { return CalendarGridSlot(day: days[index].start, minute: nil) }
        let minute = (point.y - allDayHeight + scrollOffset) / hourHeight * 60
        return CalendarGridSlot(
            day: days[index].start, minute: min(max(minute, 0), Double(CalendarGridClock.minutesPerDay)))
    }
}

/// The rows of a month. Also the bars of an all-day area, which is one such row.
nonisolated struct DayRowSurface: CalendarGridSurface {
    struct Row: Hashable, Sendable {
        let days: [CalendarGridDay]
        let layout: DayRowLayout
        let minY: CGFloat
        let height: CGFloat
    }

    let rows: [Row]
    /// Leading space taken by the week numbers.
    let gutter: CGFloat
    let width: CGFloat
    /// Above the first lane: the day's number.
    let dayNumberHeight: CGFloat
    let laneHeight: CGFloat

    func hit(at point: CGPoint) -> CalendarGridHit {
        guard point.x >= gutter, point.x <= width, let row = row(at: point.y), !row.days.isEmpty else {
            return .nothing
        }
        let dayWidth = (width - gutter) / CGFloat(row.days.count)
        let y = point.y - row.minY - dayNumberHeight
        if y >= 0,
            let hit = Self.hit(
                x: point.x - gutter, lane: Int(y / laneHeight), dayWidth: dayWidth, in: row.layout)
        {
            return hit
        }
        return nearestSlot(to: point).map(CalendarGridHit.slot) ?? .nothing
    }

    func nearestSlot(to point: CGPoint) -> CalendarGridSlot? {
        guard let row = row(at: point.y) ?? (point.y < 0 ? rows.first : rows.last), !row.days.isEmpty else {
            return nil
        }
        let dayWidth = (width - gutter) / CGFloat(row.days.count)
        guard dayWidth > 0 else { return nil }
        let index = min(max(Int((point.x - gutter) / dayWidth), 0), row.days.count - 1)
        return CalendarGridSlot(day: row.days[index].start, minute: nil)
    }

    private func row(at y: CGFloat) -> Row? { rows.first { $0.minY <= y && y < $0.minY + $0.height } }

    /// The bar at a lane, `x` being measured from the first day.
    static func hit(x: CGFloat, lane: Int, dayWidth: CGFloat, in layout: DayRowLayout) -> CalendarGridHit? {
        guard dayWidth > 0, x >= 0 else { return nil }
        let day = min(Int(x / dayWidth), layout.dayCount - 1)
        guard let bar = layout.visible.first(where: { $0.lane == lane && $0.days.contains(day) }) else { return nil }
        // Only bars have ends to pull: a dot is a time within the day.
        guard bar.item.canMove, bar.item.isAllDay || !TimeGridLayout.isOnTimeAxis(bar.item) else {
            return .item(bar.item, edge: nil)
        }
        let minX = CGFloat(bar.firstDay) * dayWidth
        let maxX = CGFloat(bar.lastDay + 1) * dayWidth
        let reach = min(TimeGridSurface.edgeReach, (maxX - minX) / 4)
        if !bar.continuesBefore, x < minX + reach { return .item(bar.item, edge: .start) }
        if !bar.continuesAfter, x > maxX - reach { return .item(bar.item, edge: .end) }
        return .item(bar.item, edge: nil)
    }
}

/// Twelve small months.
nonisolated struct YearSurface: CalendarGridSurface {
    struct Month: Hashable, Sendable {
        let start: Date
        /// Six rows of seven, nil outside the month.
        let days: [CalendarGridDay?]
        /// Of the block of days, without the month's name and weekday letters.
        let frame: CGRect
    }

    static let rows = 6
    static let columns = 7

    let months: [Month]

    func hit(at point: CGPoint) -> CalendarGridHit {
        guard let month = months.first(where: { $0.frame.contains(point) }),
            let day = Self.day(in: month, at: point)
        else { return .nothing }
        return .slot(CalendarGridSlot(day: day.start, minute: nil))
    }

    func nearestSlot(to point: CGPoint) -> CalendarGridSlot? {
        // Between months there is no nearest day worth guessing: the drag keeps its last one.
        if case .slot(let slot) = hit(at: point) { slot } else { nil }
    }

    private static func day(in month: Month, at point: CGPoint) -> CalendarGridDay? {
        let column = min(Int((point.x - month.frame.minX) / (month.frame.width / CGFloat(columns))), columns - 1)
        let row = min(Int((point.y - month.frame.minY) / (month.frame.height / CGFloat(rows))), rows - 1)
        let index = row * columns + column
        return month.days.indices.contains(index) ? month.days[index] : nil
    }
}
