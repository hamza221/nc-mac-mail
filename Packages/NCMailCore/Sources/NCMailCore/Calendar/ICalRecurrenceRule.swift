// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public enum ICalWeekday: Int, Sendable, CaseIterable, Codable {
    case monday, tuesday, wednesday, thursday, friday, saturday, sunday

    public var code: String { ["MO", "TU", "WE", "TH", "FR", "SA", "SU"][rawValue] }

    public init?(code: some StringProtocol) {
        guard let match = Self.allCases.first(where: { $0.code == code.uppercased() }) else { return nil }
        self = match
    }
}

/// What an object says about repeating. A rule this engine cannot expand is a value, not an
/// error: the event is still shown once, and the text is never rewritten (ADR-0143).
public enum ICalRecurrence: Sendable, Equatable {
    case rule(ICalRecurrenceRule)
    case unsupported(String)

    public init(_ raw: String) {
        self = ICalRecurrenceRule(raw).map(ICalRecurrence.rule) ?? .unsupported(raw)
    }

    public var rawValue: String {
        switch self {
        case .rule(let rule): rule.rawValue
        case .unsupported(let raw): raw
        }
    }
}

/// An RFC 5545 §3.3.10 recurrence rule.
public struct ICalRecurrenceRule: Sendable, Equatable {
    public enum Frequency: String, Sendable, CaseIterable, Codable {
        case secondly = "SECONDLY"
        case minutely = "MINUTELY"
        case hourly = "HOURLY"
        case daily = "DAILY"
        case weekly = "WEEKLY"
        case monthly = "MONTHLY"
        case yearly = "YEARLY"
    }

    /// `MO`, or `-1FR` for the last Friday of the month or year.
    public struct Day: Sendable, Hashable {
        public var weekday: ICalWeekday
        public var ordinal: Int?

        public init(_ weekday: ICalWeekday, ordinal: Int? = nil) {
            self.weekday = weekday
            self.ordinal = ordinal
        }
    }

    public var frequency: Frequency
    public var interval: Int
    public var count: Int?
    public var until: ICalDateTime?
    public var weekStart: ICalWeekday?
    public var months: [Int] = []
    public var weekNumbers: [Int] = []
    public var yearDays: [Int] = []
    public var monthDays: [Int] = []
    public var days: [Day] = []
    public var hours: [Int] = []
    public var minutes: [Int] = []
    public var seconds: [Int] = []
    public var setPositions: [Int] = []

    public init(frequency: Frequency, interval: Int = 1, count: Int? = nil, until: ICalDateTime? = nil) {
        self.frequency = frequency
        self.interval = interval
        self.count = count
        self.until = until
    }

    public var isEndless: Bool { count == nil && until == nil }

    /// Nil when the rule holds anything outside RFC 5545, so that a caller shows the event once
    /// instead of guessing.
    public init?(_ raw: String) {
        var parts: [String: String] = [:]
        for token in raw.split(separator: ";") {
            let pair = token.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, parts.updateValue(String(pair[1]), forKey: pair[0].uppercased()) == nil else {
                return nil
            }
        }
        guard let frequency = parts.removeValue(forKey: "FREQ").flatMap({ Frequency(rawValue: $0.uppercased()) })
        else { return nil }
        self.init(frequency: frequency)
        for (name, value) in parts {
            guard read(name, value) else { return nil }
        }
        guard isMeaningful else { return nil }
    }

    private mutating func read(_ name: String, _ value: String) -> Bool {
        switch name {
        case "INTERVAL":
            // The bound only keeps the date arithmetic far from overflow.
            guard let number = Int(value), (1...Int(Int32.max)).contains(number) else { return false }
            interval = number
        case "COUNT":
            guard let number = Int(value), number > 0 else { return false }
            count = number
        case "UNTIL":
            let time = ICalDateTime(raw: value)
            guard time.wall != nil else { return false }
            until = time
        case "WKST":
            guard let day = ICalWeekday(code: value) else { return false }
            weekStart = day
        case "BYDAY":
            days = value.split(separator: ",", omittingEmptySubsequences: false).compactMap(Self.day)
            return days.count == value.count(where: { $0 == "," }) + 1
        case "BYMONTH": return Self.numbers(value, 1...12, signed: false, into: &months)
        case "BYWEEKNO": return Self.numbers(value, 1...53, signed: true, into: &weekNumbers)
        case "BYYEARDAY": return Self.numbers(value, 1...366, signed: true, into: &yearDays)
        case "BYMONTHDAY": return Self.numbers(value, 1...31, signed: true, into: &monthDays)
        case "BYHOUR": return Self.numbers(value, 0...23, signed: false, into: &hours)
        case "BYMINUTE": return Self.numbers(value, 0...59, signed: false, into: &minutes)
        case "BYSECOND": return Self.numbers(value, 0...60, signed: false, into: &seconds)
        case "BYSETPOS": return Self.numbers(value, 1...366, signed: true, into: &setPositions)
        default: return false
        }
        return true
    }

    private static func numbers(
        _ value: String, _ range: ClosedRange<Int>, signed: Bool, into list: inout [Int]
    ) -> Bool {
        for token in value.split(separator: ",", omittingEmptySubsequences: false) {
            guard let number = Int(token), range.contains(signed ? abs(number) : number) else { return false }
            list.append(number)
        }
        return true
    }

    private static func day(_ token: Substring) -> Day? {
        guard let weekday = ICalWeekday(code: token.suffix(2)) else { return nil }
        let prefix = token.dropLast(2)
        if prefix.isEmpty { return Day(weekday) }
        guard let ordinal = Int(prefix), (1...53).contains(abs(ordinal)) else { return nil }
        return Day(weekday, ordinal: ordinal)
    }

    /// The combinations RFC 5545 forbids have no agreed meaning, so they count as unsupported.
    /// An ordinal in a weekly or daily `BYDAY` is the exception: it is ignored, as the server does.
    private var isMeaningful: Bool {
        if !weekNumbers.isEmpty && (frequency != .yearly || days.contains { $0.ordinal != nil }) { return false }
        if !yearDays.isEmpty && [.daily, .weekly, .monthly].contains(frequency) { return false }
        if !monthDays.isEmpty && frequency == .weekly { return false }
        let hasOtherPart =
            !(months.isEmpty && weekNumbers.isEmpty && yearDays.isEmpty && monthDays.isEmpty && days.isEmpty
            && hours.isEmpty && minutes.isEmpty && seconds.isEmpty)
        return setPositions.isEmpty || hasOtherPart
    }

    /// In the order the web client's `ical.js` writes, so that the same choices give the same text.
    public var rawValue: String {
        var parts = ["FREQ=" + frequency.rawValue]
        func add(_ name: String, _ values: [String]) {
            if !values.isEmpty { parts.append(name + "=" + values.joined(separator: ",")) }
        }
        func add(_ name: String, _ values: [Int]) { add(name, values.map(String.init)) }
        if let count { add("COUNT", [count]) }
        if interval != 1 { add("INTERVAL", [interval]) }
        add("BYMONTH", months)
        add("BYWEEKNO", weekNumbers)
        add("BYYEARDAY", yearDays)
        add("BYMONTHDAY", monthDays)
        add("BYDAY", days.map { ($0.ordinal.map(String.init) ?? "") + $0.weekday.code })
        add("BYHOUR", hours)
        add("BYMINUTE", minutes)
        add("BYSECOND", seconds)
        add("BYSETPOS", setPositions)
        if let until { add("UNTIL", [until.raw]) }
        if let weekStart { add("WKST", [weekStart.code]) }
        return parts.joined(separator: ";")
    }
}
