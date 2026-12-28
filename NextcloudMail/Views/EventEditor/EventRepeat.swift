// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// The repeat options of the web client's editor (`recurrenceRule.js`), and the rule they make.
///
/// A rule that says more than these options can is kept until one of them is changed.
nonisolated struct EventRepeat: Equatable, Sendable {
    enum Frequency: Hashable, Sendable {
        case never, daily, weekly, monthly, yearly
        /// Something this editor does not offer, such as every hour.
        case other
    }

    enum End: Hashable, Sendable {
        case never
        /// The last day, as a reading (``ICalEventTimes``).
        case on(Date)
        case after(Int)
    }

    struct Options: Hashable, Sendable {
        var frequency = Frequency.never
        var interval = 1
        /// Of a weekly rule, in the order they were chosen: that is how the web client writes them.
        var weekdays: [ICalWeekday] = []
        var months: [Int] = []
        /// Days of the month. Empty when ``position`` says it instead.
        var monthDays: [Int] = []
        /// 1 to 5, or -1 and -2 from the end, of the days in ``positionDays``.
        var position: Int?
        var positionDays: [ICalWeekday] = []
        var end = End.never
    }

    static let intervals = 1...366
    static let counts = 1...3_500
    static let positions = [1, 2, 3, 4, 5, -2, -1]
    static let workdays: [ICalWeekday] = [.monday, .tuesday, .wednesday, .thursday, .friday]
    /// Sunday first, here and below, is how the web client writes them.
    static let weekend: [ICalWeekday] = [.sunday, .saturday]
    static let everyDay: [ICalWeekday] = [.sunday] + workdays + [.saturday]
    /// What "On the first …" can name.
    static let positionChoices: [[ICalWeekday]] = ICalWeekday.allCases.map { [$0] } + [everyDay, workdays, weekend]

    private(set) var options = Options()
    /// What the event says, and the options it was read as.
    private let source: ICalRecurrence?
    private let sourceOptions: Options
    private let isSourceComplete: Bool

    init() {
        source = nil
        sourceOptions = Options()
        isSourceComplete = true
    }

    init(_ recurrence: ICalRecurrence?, times: ICalEventTimes, displayZone: TimeZone) {
        source = recurrence
        switch recurrence {
        case nil:
            isSourceComplete = true
        case .unsupported:
            options.frequency = .other
            isSourceComplete = false
        case .rule(let rule):
            (options, isSourceComplete) = Self.read(rule, times: times, displayZone: displayZone)
        }
        sourceOptions = options
    }

    /// The event repeats in a way the options do not show in full, and nobody has changed them.
    var isIncomplete: Bool { !isSourceComplete && options == sourceOptions }

    var isRepeating: Bool { options.frequency != .never }

    // MARK: - Editing

    mutating func change(_ edit: (inout Options) -> Void) { edit(&options) }

    /// Another frequency starts from the event's own day, as on the web. The end stays.
    mutating func setFrequency(_ frequency: Frequency, times: ICalEventTimes) {
        guard frequency != options.frequency else { return }
        let start = times.startDay
        var new = Options()
        new.frequency = frequency
        if frequency != .never {
            new.interval = options.interval
            new.end = options.end
        }
        switch frequency {
        case .weekly: new.weekdays = [start.weekday]
        case .monthly: new.monthDays = [start.day]
        case .yearly:
            new.months = [start.month]
            new.monthDays = [start.day]
        case .never, .daily, .other: break
        }
        options = new
    }

    /// Between "on day 13" and "on the second Wednesday".
    mutating func setUsesPosition(_ usesPosition: Bool, times: ICalEventTimes) {
        guard usesPosition != (options.position != nil) else { return }
        let start = times.startDay
        options.monthDays = usesPosition ? [] : [start.day]
        options.position = usesPosition ? (start.day - 1) / 7 + 1 : nil
        options.positionDays = usesPosition ? [start.weekday] : []
    }

    /// The web's first suggestion for each kind of end.
    mutating func setEndsOnDate(times: ICalEventTimes) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let step: (Calendar.Component, Int) =
            switch options.frequency {
            case .daily: (.day, 7)
            case .weekly: (.day, 28)
            case .yearly: (.year, 10)
            default: (.year, 1)
            }
        options.end = .on(calendar.date(byAdding: step.0, value: step.1, to: times.start) ?? times.start)
    }

    /// The rule after the event moved to another day: a part that only said the old day says the new
    /// one ([ADR-0212](../../../docs/decisions/0212-the-repeat-rule-follows-the-event.md)).
    func following(from old: ICalEventTimes, to new: ICalEventTimes) -> EventRepeat {
        guard !isIncomplete else { return self }
        let (from, to) = (old.startDay, new.startDay)
        var result = self
        if options.weekdays == [from.weekday] { result.options.weekdays = [to.weekday] }
        if options.months == [from.month] { result.options.months = [to.month] }
        if options.monthDays == [from.day] { result.options.monthDays = [to.day] }
        if options.positionDays == [from.weekday], options.position == (from.day - 1) / 7 + 1 {
            result.options.positionDays = [to.weekday]
            result.options.position = (to.day - 1) / 7 + 1
        }
        return result
    }

    // MARK: - Writing

    func recurrence(for times: ICalEventTimes, displayZone: TimeZone) -> ICalRecurrence? {
        if options == sourceOptions { return source }
        let frequency: ICalRecurrenceRule.Frequency
        switch options.frequency {
        case .never: return nil
        case .other: return source
        case .daily: frequency = .daily
        case .weekly: frequency = .weekly
        case .monthly: frequency = .monthly
        case .yearly: frequency = .yearly
        }
        var rule = ICalRecurrenceRule(frequency: frequency, interval: options.interval)
        rule.months = options.months
        rule.monthDays = options.monthDays
        rule.days = (options.weekdays + options.positionDays).map { ICalRecurrenceRule.Day($0) }
        rule.setPositions = options.position.map { [$0] } ?? []
        switch options.end {
        case .never: break
        case .after(let count): rule.count = count
        case .on(let day): rule.until = Self.until(day, times: times, displayZone: displayZone)
        }
        if case .rule(let old) = source {
            // Only the week of "every two weeks on Monday and Sunday" depends on it.
            rule.weekStart = old.weekStart
            // Its exact moment, where the day is the same one.
            if options.end == sourceOptions.end, let until = old.until, until.isDateOnly == times.isAllDay {
                rule.until = until
            }
        }
        return .rule(rule)
    }

    /// The whole last day belongs to the series. `UNTIL` is a day for an all-day event, a clock
    /// reading for a floating one, and an instant in UTC otherwise (RFC 5545 §3.3.10).
    private static func until(_ day: Date, times: ICalEventTimes, displayZone: TimeZone) -> ICalDateTime {
        if times.isAllDay { return .allDay(day, in: .gmt) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let lastSecond = calendar.startOfDay(for: day).addingTimeInterval(86_399)
        let reading = ICalDateTime.floating(lastSecond, in: .gmt)
        switch times.startZone {
        case .floating: return reading
        case .utc: return .utc(lastSecond)
        case .named(let id):
            let zone = TimeZone(identifier: id) ?? displayZone
            return .utc(ICalendar().date(of: reading, displayZone: zone) ?? lastSecond)
        }
    }

    // MARK: - Reading

    /// The options closest to a rule, and whether they say all of it.
    private static func read(
        _ rule: ICalRecurrenceRule, times: ICalEventTimes, displayZone: TimeZone
    ) -> (Options, Bool) {
        let start = times.startDay
        var options = Options()
        options.interval = rule.interval
        var isComplete =
            rule.hours.isEmpty && rule.minutes.isEmpty && rule.seconds.isEmpty && rule.weekNumbers.isEmpty
            && rule.yearDays.isEmpty && (rule.count == nil || rule.until == nil)
        if let count = rule.count {
            options.end = .after(count)
        } else if let until = rule.until {
            options.end = .on(day(of: until, times: times, displayZone: displayZone) ?? times.start)
        }

        let plainDays = rule.days.filter { $0.ordinal == nil }.map(\.weekday)
        switch rule.frequency {
        case .daily:
            options.frequency = .daily
            isComplete =
                isComplete && rule.days.isEmpty && rule.monthDays.isEmpty && rule.months.isEmpty
                && rule.setPositions.isEmpty
        case .weekly:
            options.frequency = .weekly
            options.weekdays = plainDays.isEmpty ? [start.weekday] : plainDays
            isComplete =
                isComplete && plainDays.count == rule.days.count && rule.months.isEmpty && rule.setPositions.isEmpty
        case .monthly, .yearly:
            let isYearly = rule.frequency == .yearly
            options.frequency = isYearly ? .yearly : .monthly
            if isYearly {
                options.months = rule.months.isEmpty ? [start.month] : rule.months
                // Without a month the day is one of the whole year.
                if rule.months.isEmpty, !(rule.days.isEmpty && rule.monthDays.isEmpty) { isComplete = false }
            } else if !rule.months.isEmpty {
                isComplete = false
            }
            if let position = readPosition(rule) {
                (options.position, options.positionDays) = position
                isComplete = isComplete && rule.monthDays.isEmpty
            } else {
                options.monthDays = rule.monthDays.filter { $0 > 0 }
                isComplete =
                    isComplete && rule.days.isEmpty && rule.setPositions.isEmpty
                    && options.monthDays == rule.monthDays
                if options.monthDays.isEmpty { options.monthDays = [start.day] }
            }
        case .hourly, .minutely, .secondly:
            options.frequency = .other
            isComplete = false
        }
        return (options, isComplete)
    }

    /// `BYDAY=3WE` and `BYDAY=WE;BYSETPOS=3` both say "on the third Wednesday".
    private static func readPosition(_ rule: ICalRecurrenceRule) -> (Int, [ICalWeekday])? {
        if rule.setPositions.isEmpty, rule.days.count == 1, let day = rule.days.first, let ordinal = day.ordinal,
            positions.contains(ordinal)
        {
            return (ordinal, [day.weekday])
        }
        guard rule.setPositions.count == 1, let position = rule.setPositions.first, positions.contains(position),
            rule.days.allSatisfy({ $0.ordinal == nil }),
            let days = positionChoices.first(where: { Set($0) == Set(rule.days.map(\.weekday)) })
        else { return nil }
        return (position, days)
    }

    private static func day(of until: ICalDateTime, times: ICalEventTimes, displayZone: TimeZone) -> Date? {
        guard !until.isDateOnly, until.raw.hasSuffix("Z"), case .named(let id) = times.startZone,
            let date = until.date
        else { return ICalendar().date(of: until, displayZone: .gmt) }
        return ICalDateTime.reading(of: date, in: TimeZone(identifier: id) ?? displayZone)
    }
}

// MARK: - In words

/// A repeat rule as a sentence, as the web client puts it (`recurrenceRuleFormat.js`).
nonisolated struct EventRepeatText: Sendable {
    let calendar: Calendar
    let locale: Locale

    func summary(_ repetition: EventRepeat) -> String {
        let options = repetition.options
        let parts: [String?] =
            switch options.frequency {
            case .never: [String(localized: "Does not repeat")]
            case .other: [String(localized: "Repeats in another way")]
            case .daily: [every(options), end(options.end)]
            case .weekly:
                [
                    every(options), String(localized: "on \(list(options.weekdays.sorted(by: isEarlier)))"),
                    end(options.end),
                ]
            case .monthly: [every(options), day(options), end(options.end)]
            case .yearly:
                [
                    every(options), String(localized: "in \(list(options.months.sorted().map(month)))"), day(options),
                    end(options.end),
                ]
            }
        return parts.compactMap(\.self).joined(separator: " ")
    }

    private func every(_ options: EventRepeat.Options) -> String {
        let count = options.interval
        switch options.frequency {
        case .daily:
            return count == 1 ? String(localized: "Daily") : String(localized: "Every \(count) days")
        case .weekly:
            return count == 1 ? String(localized: "Weekly") : String(localized: "Every \(count) weeks")
        case .monthly:
            return count == 1 ? String(localized: "Monthly") : String(localized: "Every \(count) months")
        case .yearly:
            return count == 1 ? String(localized: "Yearly") : String(localized: "Every \(count) years")
        case .never, .other: return ""
        }
    }

    private func day(_ options: EventRepeat.Options) -> String {
        if let position = options.position {
            return String(localized: "on the \(ordinal(position)) \(days(options.positionDays))")
        }
        let days = options.monthDays.sorted().map { $0.formatted(.number.locale(locale)) }
        return days.count == 1
            ? String(localized: "on day \(list(days))") : String(localized: "on days \(list(days))")
    }

    private func end(_ end: EventRepeat.End) -> String? {
        switch end {
        case .never: return nil
        case .on(let day):
            var style = Date.FormatStyle(date: .numeric, time: .omitted, locale: locale, calendar: calendar)
            style.timeZone = .gmt
            return String(localized: "until \(day.formatted(style))")
        case .after(let count): return count == 1 ? String(localized: "once") : String(localized: "\(count) times")
        }
    }

    func ordinal(_ position: Int) -> String {
        switch position {
        case 1: String(localized: "first")
        case 2: String(localized: "second")
        case 3: String(localized: "third")
        case 4: String(localized: "fourth")
        case 5: String(localized: "fifth")
        case -2: String(localized: "second to last")
        default: String(localized: "last")
        }
    }

    /// The days of "on the first …".
    func days(_ days: [ICalWeekday]) -> String {
        switch Set(days) {
        case Set(ICalWeekday.allCases): String(localized: "day")
        case Set(EventRepeat.workdays): String(localized: "weekday")
        case Set(EventRepeat.weekend): String(localized: "weekend day")
        default: list(days.sorted(by: isEarlier))
        }
    }

    func name(_ day: ICalWeekday) -> String { symbols.weekdaySymbols[(day.rawValue + 1) % 7] }
    func shortName(_ day: ICalWeekday) -> String { symbols.shortWeekdaySymbols[(day.rawValue + 1) % 7] }
    func month(_ number: Int) -> String { symbols.monthSymbols[(number - 1) % symbols.monthSymbols.count] }
    func shortMonth(_ number: Int) -> String {
        symbols.shortMonthSymbols[(number - 1) % symbols.shortMonthSymbols.count]
    }

    /// The week as the user's calendar begins it.
    var week: [ICalWeekday] { ICalWeekday.allCases.sorted(by: isEarlier) }

    private func isEarlier(_ one: ICalWeekday, _ other: ICalWeekday) -> Bool { place(one) < place(other) }
    private func place(_ day: ICalWeekday) -> Int { ((day.rawValue + 1) % 7 - (calendar.firstWeekday - 1) + 7) % 7 }

    private func list(_ days: [ICalWeekday]) -> String { list(days.map(name)) }
    private func list(_ words: [String]) -> String {
        words.formatted(.list(type: .and, width: .narrow).locale(locale))
    }

    /// iCalendar's months are the Gregorian ones, whatever calendar the user has.
    private var symbols: Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.locale = locale
        return gregorian
    }
}
