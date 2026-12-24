// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Walks the starts one `RRULE` generates, in order, beginning with `DTSTART`.
///
/// Stamps are instants for a zoned series and wall seconds for a floating or all-day one
/// (whose `zone` is then `.utc`). `DTSTART` is always the first start and always counts, even
/// when the rule itself would not produce it: RFC 5545 leaves that case undefined and the
/// server decides it this way.
struct ICalRuleIterator {
    private let rule: ICalRecurrenceRule
    private let zone: ICalZone
    private let start: Int
    private let until: Int?
    private let startWall: Int
    private let startDay: Int
    private let startDate: (year: Int, month: Int, day: Int)
    private let weekStart: Int
    /// Times of day for a daily or longer rule; offsets inside one unit for a shorter one.
    private let times: [Int]
    private let subdaily: SubdailyPlan?

    private var emitted = 0
    private var last: Int
    private var period = 0
    private var walls: [Int] = []
    private var days: [Int] = []
    private var nextDay = 0
    private var buffer: [Int] = []
    private var nextInBuffer = 0
    private var checkedDay: (day: Int, matches: Bool)?

    /// Work left. A rule can ask for millions of candidates that are all counted or filtered
    /// away, and an invitation must not be able to buy that much time.
    private var budget: Int
    /// True once the walk stopped for lack of budget rather than because the rule ended.
    private(set) var isExhausted = false

    static let defaultBudget = 200_000

    private struct SubdailyPlan {
        var step: Int
        var unit: Int
        var base: Int
        /// No `BY…` part, so the nth unit is the nth start and a `COUNT` needs no counting.
        var isPlain: Bool
    }

    init(rule: ICalRecurrenceRule, start: Int, zone: ICalZone, until: Int?, budget: Int = defaultBudget) {
        self.rule = rule
        self.zone = zone
        self.start = start
        // The server ignores UNTIL when there is a COUNT, and shows an event whose UNTIL
        // precedes its start once.
        self.until = rule.count == nil ? until : nil
        self.budget = budget
        last = start
        startWall = zone.wall(at: start)
        startDay = CivilTime.floorDiv(startWall, CivilTime.secondsPerDay)
        startDate = CivilTime.components(ofDay: startDay)
        weekStart = (rule.weekStart ?? .monday).rawValue

        let time = startWall - startDay * CivilTime.secondsPerDay
        let hours = rule.hours.isEmpty ? [time / 3_600] : rule.hours
        let minutes = rule.minutes.isEmpty ? [time / 60 % 60] : rule.minutes
        let seconds = rule.seconds.isEmpty ? [time % 60] : rule.seconds
        func sum(_ outer: [Int], _ size: Int, _ inner: [Int]) -> [Int] {
            Set(outer.flatMap { value in inner.map { value * size + $0 } }).sorted()
        }
        switch rule.frequency {
        case .hourly:
            times = sum(minutes, 60, seconds)
        case .minutely:
            times = Set(seconds).sorted()
        case .secondly:
            times = [0]
        case .daily, .weekly, .monthly, .yearly:
            times = sum(sum(hours, 60, minutes), 60, seconds)
        }

        let unit: Int? =
            switch rule.frequency {
            case .hourly: 3_600
            case .minutely: 60
            case .secondly: 1
            default: nil
            }
        if let unit {
            // Even "every hour" steps on the wall clock, as the server does: the hour that autumn
            // repeats happens once, and "every six hours" keeps its hours across a change.
            subdaily = SubdailyPlan(
                step: unit * rule.interval,
                unit: unit,
                base: startWall - CivilTime.floorMod(startWall, unit),
                isPlain: rule.months.isEmpty && rule.yearDays.isEmpty && rule.monthDays.isEmpty && rule.days.isEmpty
                    && rule.hours.isEmpty && rule.minutes.isEmpty && rule.seconds.isEmpty)
        } else {
            subdaily = nil
            // The first days of January belong to the last week of the year before.
            if !rule.weekNumbers.isEmpty && rule.interval == 1 { period = -1 }
        }
    }

    /// Jumps to just before `stamp`, so that a rule from 1990 costs the same as one from today.
    /// Only a rule with a `COUNT` has to be walked from its start, to know where it ends.
    mutating func skip(to stamp: Int) {
        guard emitted == 0, stamp > start else { return }
        if let subdaily {
            guard rule.count == nil || subdaily.isPlain else { return }
            // Clocks go back by an hour, and never by three. Every second of margin is a step of
            // a rule that repeats every second.
            let wall = zone.wall(at: stamp) - 3 * 3_600
            let target = CivilTime.floorDiv(wall - subdaily.base, subdaily.step) - 1
            guard target > 0 else { return }
            period = target
            emitted = target
        } else {
            guard rule.count == nil else { return }
            let day = CivilTime.floorDiv(stamp, CivilTime.secondsPerDay) - 2
            let date = CivilTime.components(ofDay: day)
            let distance =
                switch rule.frequency {
                case .daily: day - startDay
                case .weekly: (day - startDay) / 7
                case .monthly: (date.year - startDate.year) * 12 + date.month - startDate.month
                default: date.year - startDate.year
                }
            // One period early: a week or an ISO year may begin before the date that names it.
            let target = distance / rule.interval - 1
            guard target > 0 else { return }
            period = target
            emitted = 1
        }
    }

    mutating func next() -> Int? {
        if emitted == 0 {
            emitted = 1
            return start
        }
        while true {
            if let count = rule.count, emitted >= count { return nil }
            guard let candidate = nextCandidate() else { return nil }
            guard candidate > last else { continue }
            if let until, candidate > until { return nil }
            last = candidate
            emitted += 1
            return candidate
        }
    }

    // MARK: - Candidates

    private mutating func nextCandidate() -> Int? {
        while true {
            guard budget > 0 else {
                isExhausted = true
                return nil
            }
            budget -= 1
            if nextInBuffer < buffer.count {
                nextInBuffer += 1
                return buffer[nextInBuffer - 1]
            }
            nextInBuffer = 0
            buffer.removeAll(keepingCapacity: true)
            if let subdaily {
                guard stepSubdaily(subdaily) else { return nil }
            } else if nextDay < days.count {
                fillBuffer(day: days[nextDay])
                nextDay += 1
            } else {
                guard loadPeriod() else { return nil }
            }
        }
    }

    private mutating func fillBuffer(day: Int) {
        let midnight = day * CivilTime.secondsPerDay
        for time in times { buffer.append(zone.instant(ofWall: midnight + time)) }
        // A time that spring skips lands after ones that follow it on the clock.
        if buffer.count > 1 { buffer.sort() }
    }

    /// Fills `days` with the days of the current period, or `buffer` when `BYSETPOS` picks
    /// single starts out of it. False when there is no later period.
    private mutating func loadPeriod() -> Bool {
        days.removeAll(keepingCapacity: true)
        nextDay = 0
        let offset = period * rule.interval
        period += 1
        switch rule.frequency {
        case .daily:
            let day = startDay + offset
            guard day * CivilTime.secondsPerDay <= CivilTime.lastWall else { return false }
            if matchesLimits(day) { days.append(day) }
        case .weekly:
            let weekday = CivilTime.weekday(ofDay: startDay)
            let first = startDay - CivilTime.floorMod(weekday - weekStart, 7) + offset * 7
            guard first * CivilTime.secondsPerDay <= CivilTime.lastWall else { return false }
            let weekdays = rule.days.isEmpty ? [weekday] : rule.days.map(\.weekday.rawValue)
            days = weekdays.map { first + CivilTime.floorMod($0 - weekStart, 7) }.filter { matchesMonth($0) }
        case .monthly:
            let index = startDate.year * 12 + startDate.month - 1 + offset
            guard index / 12 <= 9_999 else { return false }
            let month = index % 12 + 1
            if rule.months.isEmpty || rule.months.contains(month) {
                addDays(ofMonth: month, year: index / 12)
            }
        case .yearly:
            let year = startDate.year + offset
            guard year <= 9_999 else { return false }
            addDays(ofYear: year)
        case .hourly, .minutely, .secondly:
            return false
        }
        if days.count > 1 { days = Set(days).sorted() }
        if !rule.setPositions.isEmpty {
            let total = days.count * times.count
            let picked = Set(rule.setPositions.map { $0 > 0 ? $0 - 1 : total + $0 }).filter { (0..<total).contains($0) }
            buffer = picked.map { index in
                let wall = days[index / times.count] * CivilTime.secondsPerDay + times[index % times.count]
                return zone.instant(ofWall: wall)
            }
            .sorted()
            days.removeAll(keepingCapacity: true)
        }
        return true
    }

    private mutating func addDays(ofMonth month: Int, year: Int) {
        let first = CivilTime.day(year: year, month: month, day: 1)
        let length = CivilTime.daysInMonth(year: year, month: month)
        if !rule.monthDays.isEmpty {
            for number in rule.monthDays {
                let day = number > 0 ? number : length + 1 + number
                // The 31st of a shorter month does not exist, and is skipped rather than moved.
                guard (1...length).contains(day) else { continue }
                if rule.days.isEmpty || matchesWeekday(first + day - 1, first: first, length: length) {
                    days.append(first + day - 1)
                }
            }
        } else if !rule.days.isEmpty {
            addWeekdays(first: first, length: length)
        } else if startDate.day <= length {
            days.append(first + startDate.day - 1)
        }
    }

    private mutating func addDays(ofYear year: Int) {
        let first = CivilTime.day(year: year, month: 1, day: 1)
        let length = CivilTime.isLeap(year) ? 366 : 365
        if !rule.weekNumbers.isEmpty {
            let weekOne = firstWeek(ofYear: year)
            let weeks = (firstWeek(ofYear: year + 1) - weekOne) / 7
            let weekdays =
                rule.days.isEmpty ? [CivilTime.weekday(ofDay: startDay)] : rule.days.map(\.weekday.rawValue)
            for number in rule.weekNumbers {
                let week = number > 0 ? number : weeks + 1 + number
                guard (1...weeks).contains(week) else { continue }
                days += weekdays.map { weekOne + (week - 1) * 7 + CivilTime.floorMod($0 - weekStart, 7) }
            }
            days = days.filter { matchesMonth($0) && matchesMonthDay($0) && matchesYearDay($0) }
        } else if !rule.yearDays.isEmpty {
            for number in rule.yearDays {
                let day = number > 0 ? number : length + 1 + number
                guard (1...length).contains(day) else { continue }
                days.append(first + day - 1)
            }
            days = days.filter { day in
                matchesMonth(day) && matchesMonthDay(day)
                    && (rule.days.isEmpty || matchesWeekday(day, first: first, length: length))
            }
        } else if !rule.months.isEmpty || !rule.monthDays.isEmpty {
            for month in rule.months.isEmpty ? Array(1...12) : rule.months {
                addDays(ofMonth: month, year: year)
            }
        } else if !rule.days.isEmpty {
            addWeekdays(first: first, length: length)
        } else if startDate.day <= CivilTime.daysInMonth(year: year, month: startDate.month) {
            days.append(CivilTime.day(year: year, month: startDate.month, day: startDate.day))
        }
    }

    /// The days `BYDAY` names inside one month or year.
    private mutating func addWeekdays(first: Int, length: Int) {
        for item in rule.days {
            let earliest = first + CivilTime.floorMod(item.weekday.rawValue - CivilTime.weekday(ofDay: first), 7)
            let occurrences = (first + length - 1 - earliest) / 7 + 1
            if let ordinal = item.ordinal {
                let index = ordinal > 0 ? ordinal - 1 : occurrences + ordinal
                if (0..<occurrences).contains(index) { days.append(earliest + index * 7) }
            } else {
                days += (0..<occurrences).map { earliest + $0 * 7 }
            }
        }
    }

    private func matchesWeekday(_ day: Int, first: Int, length: Int) -> Bool {
        let weekday = CivilTime.weekday(ofDay: day)
        return rule.days.contains { item in
            guard item.weekday.rawValue == weekday else { return false }
            guard let ordinal = item.ordinal else { return true }
            let position = ordinal > 0 ? (day - first) / 7 + 1 : -((first + length - 1 - day) / 7 + 1)
            return position == ordinal
        }
    }

    /// The first week with at least four days in the year, counted from `WKST`.
    private func firstWeek(ofYear year: Int) -> Int {
        let fourth = CivilTime.day(year: year, month: 1, day: 4)
        return fourth - CivilTime.floorMod(CivilTime.weekday(ofDay: fourth) - weekStart, 7)
    }

    // MARK: - Limits

    private func matchesMonth(_ day: Int) -> Bool {
        rule.months.isEmpty || rule.months.contains(CivilTime.components(ofDay: day).month)
    }

    private func matchesMonthDay(_ day: Int) -> Bool {
        if rule.monthDays.isEmpty { return true }
        let date = CivilTime.components(ofDay: day)
        let length = CivilTime.daysInMonth(year: date.year, month: date.month)
        return rule.monthDays.contains { $0 == date.day || $0 == date.day - length - 1 }
    }

    private func matchesYearDay(_ day: Int) -> Bool {
        if rule.yearDays.isEmpty { return true }
        let year = CivilTime.components(ofDay: day).year
        let number = day - CivilTime.day(year: year, month: 1, day: 1) + 1
        return rule.yearDays.contains { $0 == number || $0 == number - (CivilTime.isLeap(year) ? 367 : 366) }
    }

    /// The limits of a daily or shorter rule, where an ordinal in `BYDAY` means nothing.
    private func matchesLimits(_ day: Int) -> Bool {
        matchesMonth(day) && matchesMonthDay(day) && matchesYearDay(day)
            && (rule.days.isEmpty
                || rule.days.contains { $0.weekday.rawValue == CivilTime.weekday(ofDay: day) })
    }

    // MARK: - Hours, minutes, seconds

    /// Looks at one hour, minute or second. When it is ruled out, moves straight to the next
    /// unit that could match, so "every second in February" does not visit March.
    private mutating func stepSubdaily(_ plan: SubdailyPlan) -> Bool {
        let wall = plan.base + period * plan.step
        guard wall <= CivilTime.lastWall else { return false }
        let day = CivilTime.floorDiv(wall, CivilTime.secondsPerDay)
        let time = wall - day * CivilTime.secondsPerDay

        func advance(to target: Int) {
            period = max(period + 1, CivilTime.ceilDiv(target - plan.base, plan.step))
        }
        if checkedDay?.day != day { checkedDay = (day, matchesLimits(day)) }
        if checkedDay?.matches == false {
            advance(to: (day + 1) * CivilTime.secondsPerDay)
            return true
        }
        if !rule.hours.isEmpty && !rule.hours.contains(time / 3_600) {
            advance(to: wall + 3_600 - time % 3_600)
            return true
        }
        if plan.unit < 3_600 && !rule.minutes.isEmpty && !rule.minutes.contains(time / 60 % 60) {
            advance(to: wall + 60 - time % 60)
            return true
        }
        period += 1
        if plan.unit == 1 && !rule.seconds.isEmpty && !rule.seconds.contains(time % 60) { return true }

        if rule.setPositions.isEmpty {
            for offset in times { buffer.append(zone.instant(ofWall: wall + offset)) }
        } else {
            let picked = Set(rule.setPositions.map { $0 > 0 ? $0 - 1 : times.count + $0 })
            buffer = picked.filter(times.indices.contains).sorted().map { zone.instant(ofWall: wall + times[$0]) }
        }
        return true
    }
}
