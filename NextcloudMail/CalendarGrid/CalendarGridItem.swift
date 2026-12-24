// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NextcloudUI

/// One thing to draw in the calendar grid.
///
/// Plain values and nothing from the store, so the grid can move to `NextcloudUI` later
/// ([ADR-0145](../../docs/decisions/0145-the-calendar-grid-is-ours.md)). One occurrence of a
/// series is one item: the caller expands series and gives each occurrence its own `id`.
nonisolated struct CalendarGridItem: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case event
        case task(isCompleted: Bool)
    }

    /// Where the invitation behind an item stands. One value, because the web client's legend
    /// treats these as exclusive; ``isTentative``, ``isFree`` and ``isCancelled`` combine with it.
    enum Answer: Hashable, Sendable, CaseIterable {
        /// Accepted, or an event nobody has to answer.
        case settled
        /// The user is invited and has not answered.
        case needsAction
        case declined
        /// The user organises it and every attendee declined.
        case allDeclined
        /// Not in the calendar yet: the invitation in the message beside the compact day.
        case proposed
    }

    /// Opaque to the grid, handed back in every intent.
    var id: String
    var title: String
    var start: Date
    /// Exclusive. For an all-day item, midnight after the last day in the grid's time zone, as
    /// `start` is midnight of the first: all-day items are dates, and the caller has to place
    /// them in the zone it asks the grid to draw in.
    var end: Date
    var isAllDay: Bool
    var color: NCRGB
    var kind: Kind
    var answer: Answer
    /// The event's own status or the user's answer is "maybe".
    var isTentative: Bool
    /// Does not mark the user as busy (`TRANSP:TRANSPARENT`).
    var isFree: Bool
    var isCancelled: Bool
    var hasAttendees: Bool
    var location: String?
    /// Read by VoiceOver, because colour is the only other thing that names the calendar.
    var calendarName: String?
    /// The calendar's position in the calendar list; breaks ties between all-day bars.
    var calendarOrder: Int
    /// Whether it can be moved and resized.
    var canMove: Bool
    /// Whether a drag may turn it from timed into all-day and back. An occurrence of a series
    /// cannot: every occurrence has to be of the same kind.
    var canChangeAllDay: Bool
    /// A change of it waits for the user to choose. Drawn as a warning sign.
    var needsDecision = false

    init(
        id: String,
        title: String,
        start: Date,
        end: Date,
        isAllDay: Bool = false,
        color: NCRGB,
        kind: Kind = .event,
        answer: Answer = .settled,
        isTentative: Bool = false,
        isFree: Bool = false,
        isCancelled: Bool = false,
        hasAttendees: Bool = false,
        location: String? = nil,
        calendarName: String? = nil,
        calendarOrder: Int = 0,
        canMove: Bool = true,
        canChangeAllDay: Bool = true
    ) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.color = color
        self.kind = kind
        self.answer = answer
        self.isTentative = isTentative
        self.isFree = isFree
        self.isCancelled = isCancelled
        self.hasAttendees = hasAttendees
        self.location = location
        self.calendarName = calendarName
        self.calendarOrder = calendarOrder
        self.canMove = canMove
        self.canChangeAllDay = canChangeAllDay
    }

    var range: CalendarGridRange {
        CalendarGridRange(start: start, end: end, isAllDay: isAllDay)
    }

    /// Drawn as an outline without a fill, as in the web client.
    var isOutlined: Bool { answer != .settled }

    var isStruckThrough: Bool {
        isCancelled || answer == .declined || kind == .task(isCompleted: true)
    }

    /// The day's reading order, shared by layout, keyboard and VoiceOver: all-day first, then by
    /// start; the longer first when two start together, so it takes the leading column.
    static func precedes(_ first: Self, _ second: Self) -> Bool {
        if first.isAllDay != second.isAllDay { return first.isAllDay }
        if first.start != second.start { return first.start < second.start }
        if first.end != second.end { return first.end > second.end }
        if first.calendarOrder != second.calendarOrder { return first.calendarOrder < second.calendarOrder }
        if first.title != second.title { return first.title < second.title }
        return first.id < second.id
    }
}

/// A stretch of the calendar. All-day ranges run from midnight to the midnight after the last day.
nonisolated struct CalendarGridRange: Hashable, Sendable {
    var start: Date
    var end: Date
    var isAllDay: Bool
}

/// What the grid's selection is: an event, or the range the keyboard cursor covers.
nonisolated enum CalendarGridSelection: Hashable, Sendable {
    case item(CalendarGridItem.ID)
    case range(CalendarGridRange)
}

/// What the user asked for. The grid changes nothing itself: an event only moves when the
/// caller hands back items that say so.
enum CalendarGridIntent {
    case open(CalendarGridItem.ID)
    case create(CalendarGridRange)
    case move(CalendarGridItem.ID, to: CalendarGridRange)
    case resize(CalendarGridItem.ID, to: CalendarGridRange)
    /// Something from outside the grid, of one of the types the caller listed.
    case drop([NSItemProvider], at: CalendarGridRange)
    /// Open the day view on this day.
    case showDay(Date)
    /// Open the week view on the week starting this day.
    case showWeek(Date)
    /// The keyboard cursor left the visible days: keep the view, show this date.
    case reveal(Date)
}
