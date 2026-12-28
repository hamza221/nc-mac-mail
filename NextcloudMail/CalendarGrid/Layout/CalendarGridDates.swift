// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// One day of the grid, as the instants it runs between.
///
/// Both ends come from `Calendar`, never from adding 86,400 seconds: a day is 23 or 25 hours
/// long twice a year, and in some zones midnight itself is the hour that is skipped.
nonisolated struct CalendarGridDay: Hashable, Sendable, Identifiable {
    let start: Date
    let end: Date

    var id: Date { start }

    init(containing date: Date, calendar: Calendar) {
        start = calendar.startOfDay(for: date)
        let next = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        end = calendar.startOfDay(for: next)
    }

    func contains(_ date: Date) -> Bool { start <= date && date < end }

    /// Whether the range covers any part of the day. A range without length still counts, on the
    /// day it starts.
    func intersects(_ start: Date, _ end: Date) -> Bool {
        start < self.end && (end > self.start || start >= self.start)
    }
}

/// The days each view shows.
nonisolated struct CalendarGridDates: Sendable {
    let calendar: Calendar
    let showsWeekends: Bool

    init(_ configuration: CalendarGridConfiguration) {
        calendar = configuration.calendar
        showsWeekends = configuration.showsWeekends
    }

    /// The instants a view covers, whatever it hides: what a caller has to load for it.
    func interval(for mode: CalendarGridMode, containing date: Date) -> DateInterval {
        switch mode {
        case .day, .compactDay:
            let day = CalendarGridDay(containing: date, calendar: calendar)
            return DateInterval(start: day.start, end: day.end)
        case .week: return interval(of: .weekOfYear, containing: date)
        case .list: return interval(of: .month, containing: date)
        case .month:
            let month = interval(of: .month, containing: date)
            let first = interval(of: .weekOfYear, containing: month.start)
            let last = interval(of: .weekOfYear, containing: month.end.addingTimeInterval(-1))
            return DateInterval(start: first.start, end: last.end)
        case .year: return interval(of: .year, containing: date)
        case .yearList:
            let start = interval(of: .month, containing: date).start
            return DateInterval(start: start, end: calendar.date(byAdding: .month, value: 12, to: start) ?? start)
        }
    }

    /// The columns of a time grid.
    func columns(for mode: CalendarGridMode, containing date: Date) -> [CalendarGridDay] {
        mode == .week ? week(containing: date) : [CalendarGridDay(containing: date, calendar: calendar)]
    }

    /// The visible days of the week, in the calendar's own order.
    func week(containing date: Date) -> [CalendarGridDay] {
        visible(days(in: interval(of: .weekOfYear, containing: date)))
    }

    /// The rows of a month: every week that touches it, whole.
    func monthWeeks(containing date: Date) -> [[CalendarGridDay]] {
        var weeks: [[CalendarGridDay]] = []
        let all = interval(for: .month, containing: date)
        var start = all.start
        while start < all.end {
            weeks.append(week(containing: start))
            guard let next = calendar.date(byAdding: .weekOfYear, value: 1, to: start), next > start else { break }
            start = next
        }
        return weeks
    }

    /// The first instants of the months of the year.
    func months(inYearOf date: Date) -> [Date] {
        let year = interval(of: .year, containing: date)
        var months: [Date] = []
        var month = year.start
        while month < year.end {
            months.append(month)
            guard let next = calendar.date(byAdding: .month, value: 1, to: month), next > month else { break }
            month = next
        }
        return months
    }

    func days(in interval: DateInterval) -> [CalendarGridDay] {
        var days: [CalendarGridDay] = []
        var date = interval.start
        while date < interval.end {
            let day = CalendarGridDay(containing: date, calendar: calendar)
            days.append(day)
            date = day.end
        }
        return days
    }

    /// The day `count` visible days away, stepping over hidden weekends.
    func day(_ day: Date, movedBy count: Int, skippingHidden: Bool) -> Date {
        var date = day
        var left = abs(count)
        // Bounded: a calendar whose every day were a weekend would never leave the loop.
        for _ in 0..<(left * 7 + 7) where left > 0 {
            date = calendar.date(byAdding: .day, value: count.signum(), to: date) ?? date
            if !skippingHidden || showsWeekends || !calendar.isDateInWeekend(date) { left -= 1 }
        }
        return calendar.startOfDay(for: date)
    }

    func weekNumber(of date: Date) -> Int { calendar.component(.weekOfYear, from: date) }

    private func visible(_ days: [CalendarGridDay]) -> [CalendarGridDay] {
        showsWeekends ? days : days.filter { !calendar.isDateInWeekend($0.start) }
    }

    private func interval(of component: Calendar.Component, containing date: Date) -> DateInterval {
        // `nil` only for a component without an interval, which none of these is.
        calendar.dateInterval(of: component, for: date) ?? DateInterval(start: date, duration: 0)
    }
}

/// Between an instant and its place on a day's time axis.
///
/// The axis is the wall clock, 24 rows long whatever the day's length
/// ([ADR-0185](../../../docs/decisions/0185-the-time-axis-is-the-wall-clock.md)).
nonisolated struct CalendarGridClock: Sendable {
    static let minutesPerDay = 1_440

    let calendar: Calendar

    /// Minutes after midnight on the wall clock.
    func minute(of date: Date, in day: CalendarGridDay) -> Double {
        if date <= day.start { return 0 }
        if date >= day.end { return Double(Self.minutesPerDay) }
        let elapsed = date.timeIntervalSince(day.start)
        // Every day but two a year, elapsed time is the wall clock, and no `Calendar` call is needed.
        if day.end.timeIntervalSince(day.start) == 86_400 { return elapsed / 60 }
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        return Double((parts.hour ?? 0) * 60 + (parts.minute ?? 0)) + Double(parts.second ?? 0) / 60
    }

    /// The instant at a wall-clock minute, which may lie before or after the day itself. A time
    /// that does not exist becomes the first that does; one that happens twice, the first.
    func date(minute: Int, on day: Date) -> Date {
        let (days, rest) = minute.quotientAndRemainder(dividingBy: Self.minutesPerDay)
        let offset = rest < 0 ? days - 1 : days
        let inDay = rest < 0 ? rest + Self.minutesPerDay : rest
        let target = offset == 0 ? day : calendar.date(byAdding: .day, value: offset, to: day) ?? day
        let start = calendar.startOfDay(for: target)
        guard inDay > 0 else { return start }
        var parts = calendar.dateComponents([.era, .year, .month, .day], from: start)
        parts.hour = inDay / 60
        parts.minute = inDay % 60
        return calendar.date(from: parts) ?? start.addingTimeInterval(Double(inDay) * 60)
    }

    /// The wall-clock hours the day skips, as minutes: empty on all but one day a year.
    func missingMinutes(in day: CalendarGridDay) -> Range<Int>? {
        guard day.end.timeIntervalSince(day.start) < 86_400 else { return nil }
        guard let change = calendar.timeZone.nextDaylightSavingTimeTransition(after: day.start.addingTimeInterval(-1)),
            day.start <= change, change < day.end
        else { return nil }
        let after = Int(wallMinute(of: change))
        let gap =
            calendar.timeZone.secondsFromGMT(for: change)
            - calendar.timeZone.secondsFromGMT(for: change.addingTimeInterval(-1))
        guard gap > 0 else { return nil }
        return max(0, after - gap / 60)..<after
    }

    private func wallMinute(of date: Date) -> Double {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return Double((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
    }
}
