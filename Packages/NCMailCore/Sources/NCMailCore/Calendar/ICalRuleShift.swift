// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

extension ICalRecurrenceRule {
    /// The rule of a series after one of its dates was dragged from one clock reading to another,
    /// or nil when the rest cannot follow.
    ///
    /// A rule names its days, so moving only `DTSTART` of a weekly Monday meeting to a Tuesday would
    /// leave it on Mondays with one Tuesday in front. Days of the week and of the month move by the
    /// same distance. "The first Monday" becomes "the first Tuesday", which is what the web's editor
    /// makes of a new date, but that is not the same distance in every month. So it is refused where
    /// something is tied to single dates.
    ///
    /// - Parameter hasExceptions: dates were deleted or changed on their own, and have to go on
    ///   naming dates of the series.
    func following(from old: Int, to new: Int, hasExceptions: Bool) -> ICalRecurrenceRule? {
        let isClockNamed = !(hours.isEmpty && minutes.isEmpty && seconds.isEmpty)
        let day = CivilTime.secondsPerDay
        if isClockNamed, CivilTime.floorMod(old, day) != CivilTime.floorMod(new, day) { return nil }
        let (oldDay, newDay) = (CivilTime.floorDiv(old, day), CivilTime.floorDiv(new, day))
        guard oldDay != newDay else { return self }
        guard yearDays.isEmpty, weekNumbers.isEmpty, setPositions.isEmpty else { return nil }

        switch frequency {
        case .secondly, .minutely, .hourly, .daily:
            return months.isEmpty && monthDays.isEmpty && days.isEmpty ? self : nil
        case .weekly:
            return months.isEmpty ? shiftingWeekdays(by: newDay - oldDay) : nil
        case .monthly:
            return months.isEmpty ? naming(newDay, insteadOf: oldDay, hasExceptions: hasExceptions) : nil
        case .yearly:
            let (from, to) = (CivilTime.components(ofDay: oldDay), CivilTime.components(ofDay: newDay))
            // In December and January the year may turn. The rule then starts in the new one.
            guard months.isEmpty || months == [from.month] else { return nil }
            // Without a month, a day of the month or a weekday is every month's.
            if months.isEmpty, !(monthDays.isEmpty && days.isEmpty) { return nil }
            var rule = naming(newDay, insteadOf: oldDay, hasExceptions: hasExceptions)
            if !months.isEmpty { rule?.months = [to.month] }
            return rule
        }
    }

    private func shiftingWeekdays(by count: Int) -> ICalRecurrenceRule {
        func shifted(_ day: ICalWeekday) -> ICalWeekday {
            ICalWeekday(rawValue: CivilTime.floorMod(day.rawValue + count, 7)) ?? day
        }
        var rule = self
        rule.days = days.map { Day(shifted($0.weekday), ordinal: $0.ordinal) }
        // "Every second week on Monday and Sunday" depends on where a week begins.
        if interval > 1, days.count > 1 { rule.weekStart = shifted(weekStart ?? .monday) }
        return rule
    }

    /// For rules that find their day in a month.
    private func naming(_ newDay: Int, insteadOf oldDay: Int, hasExceptions: Bool) -> ICalRecurrenceRule? {
        let (from, to) = (CivilTime.components(ofDay: oldDay), CivilTime.components(ofDay: newDay))
        let count = newDay - oldDay
        // The same distance in every month: no month is shorter than this.
        let isSameEverywhere = from.month == to.month && from.year == to.year && max(from.day, to.day) <= 28
        var rule = self

        if days.isEmpty {
            guard isSameEverywhere || !hasExceptions else { return nil }
            if monthDays.count > 1 {
                let moved = monthDays.map { $0 + count }
                guard isSameEverywhere, (monthDays + moved).allSatisfy({ (1...28).contains($0) }) else { return nil }
                rule.monthDays = moved
            } else if let only = monthDays.first {
                guard only == from.day else { return nil }
                rule.monthDays = [to.day]
            }
            return rule
        }

        guard !hasExceptions, monthDays.isEmpty, days.count == 1, let ordinal = days.first?.ordinal,
            let weekday = ICalWeekday(rawValue: CivilTime.weekday(ofDay: newDay))
        else { return nil }
        let isInLastWeek = to.day > CivilTime.daysInMonth(year: to.year, month: to.month) - 7
        let place = (to.day - 1) / 7 + 1
        // A fifth Tuesday is missing from most months, and the last one never is.
        let isLast = isInLastWeek && (ordinal < 0 || place == 5)
        rule.days = [Day(weekday, ordinal: isLast ? -1 : place)]
        return rule
    }
}
