// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// The one date a message names.
nonisolated struct FoundDate: Hashable, Sendable {
    /// Midnight in the reader's zone when there is no time.
    let start: Date
    /// Exclusive. Nil when the text gives a time and no end.
    let end: Date?
    let hasTime: Bool

    /// What the user would need to be free for: an hour, unless the text says how long.
    var interval: DateInterval { DateInterval(start: start, end: max(end ?? start.addingTimeInterval(3_600), start)) }
}

/// Finds the date a message is about, or none
/// ([ADR-0217](../../../docs/decisions/0217-a-date-is-shown-only-when-there-is-one.md)).
///
/// `NSDataDetector` reads English, German and French whatever the system's language is. But it
/// counts from this moment, and a letter's "Thursday" is counted from the day it was written. So its
/// answer is read by kind: a date with a month gets its year from the day of sending, a weekday and
/// a "tomorrow" are counted from there, and a time alone is no date.
nonisolated struct MessageDateFinder {
    let sentAt: Date
    let now: Date
    private let calendar: Calendar

    /// Dates further ahead are contract terms and expiry dates.
    private static let horizonYears = 2
    /// A date without a year this many days before the message is a recent one, and not next year's.
    private static let recentDays = 60

    /// - Parameter timeZone: the reader's. A time without a zone is on their clock.
    init(sentAt: Date, now: Date, timeZone: TimeZone) {
        self.sentAt = sentAt
        self.now = now
        calendar = .gregorian(timeZone)
    }

    /// The subject and the sender's own words.
    func date(subject: String?, html: String?, plain: String?) -> FoundDate? {
        date(in: (subject ?? "") + "\n" + MessageOwnText.text(html: html, plain: plain))
    }

    /// Nil when there is no date, and when there are two to choose from.
    func date(in text: String) -> FoundDate? {
        let found = dates(in: text)
        let ahead = found.filter { ($0.end ?? $0.start.addingTimeInterval(1)) > now }
        return only(ahead) ?? (ahead.isEmpty ? only(found) : nil)
    }

    /// The day all of them agree on, with its time if that is one as well.
    private func only(_ dates: [FoundDate]) -> FoundDate? {
        guard let first = dates.first else { return nil }
        let day = calendar.startOfDay(for: first.start)
        guard dates.allSatisfy({ calendar.isDate($0.start, inSameDayAs: day) }) else { return nil }
        let timed = Set(dates.filter(\.hasTime))
        if let one = timed.first(where: { $0.end != nil }) ?? timed.first,
            timed.allSatisfy({ $0.start == one.start && ($0.end == nil || $0.end == one.end) })
        {
            return one
        }
        if timed.isEmpty { return Set(dates.map(\.end)).count == 1 ? first : nil }
        return FoundDate(start: day, end: calendar.date(byAdding: .day, value: 1, to: day), hasTime: false)
    }

    func dates(in text: String) -> [FoundDate] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else {
            return []
        }
        return text.split(whereSeparator: \.isNewline).flatMap { line in
            let line = String(line)
            let matches = detector.matches(in: line, range: NSRange(line.startIndex..., in: line))
                .compactMap { Match($0, in: line, calendar: calendar) }
            let times = matches.filter(\.isTimeOnly)
            return matches.filter { !$0.isTimeOnly }.compactMap { match in
                // "Thu, 14 Jan · 10:00 – 11:00" is found in two halves.
                let time = !match.hasTime && times.count == 1 ? times.first : nil
                return match.needsTime && !match.hasTime && time == nil ? nil : resolve(match, time: time)
            }
        }
    }

    // MARK: - From the day of sending

    private func resolve(_ match: Match, time: Match?) -> FoundDate? {
        guard let day = day(of: match) else { return nil }
        let clock = time ?? match
        guard clock.hasTime else {
            // The detector gives a stretch of days the length between their noons.
            let days = Int((match.duration / 86_400).rounded()) + 1
            return calendar.date(byAdding: .day, value: days, to: day)
                .map { FoundDate(start: day, end: $0, hasTime: false) }
        }
        let parts = calendar.dateComponents([.hour, .minute], from: clock.date)
        guard
            let start = calendar.date(
                bySettingHour: parts.hour ?? 0, minute: parts.minute ?? 0, second: 0, of: day)
        else { return nil }
        let isLength = clock.duration > 0 && clock.duration < 86_400
        return FoundDate(start: start, end: isLength ? start.addingTimeInterval(clock.duration) : nil, hasTime: true)
    }

    private func day(of match: Match) -> Date? {
        let sent = calendar.startOfDay(for: sentAt)
        let shown = calendar.startOfDay(for: match.date)
        let day: Date?
        switch match.kind {
        case .full: day = shown
        case .withoutYear: day = nearest(shown, weekday: match.weekday, to: sent)
        case .weekday(let weekday):
            day = calendar.nextDate(
                after: calendar.date(byAdding: .day, value: 1, to: sent)?.addingTimeInterval(-1) ?? sent,
                matching: DateComponents(weekday: weekday), matchingPolicy: .nextTime)
        case .relative(let days): day = calendar.date(byAdding: .day, value: days, to: sent)
        case .time: day = nil
        }
        guard let day, let horizon = calendar.date(byAdding: .year, value: Self.horizonYears, to: sent),
            day < horizon
        else { return nil }
        return day
    }

    /// The date in the year the writer meant: the coming one, or one that is only just over. A
    /// weekday that fits none of them is a slip somewhere, and then the date is not known.
    private func nearest(_ date: Date, weekday: Int?, to sent: Date) -> Date? {
        let parts = calendar.dateComponents([.month, .day], from: date)
        let year = calendar.component(.year, from: sent)
        return (year - 1...year + 1).lazy
            .compactMap { year -> Date? in
                let date = calendar.date(from: DateComponents(year: year, month: parts.month, day: parts.day))
                // 29 February becomes 1 March in most years.
                return date.flatMap { calendar.component(.day, from: $0) == parts.day ? $0 : nil }
            }
            .filter { weekday == nil || calendar.component(.weekday, from: $0) == weekday }
            .first { (calendar.dateComponents([.day], from: $0, to: sent).day ?? 0) <= Self.recentDays }
    }
}

/// One match of the detector, and what kind of date it is.
nonisolated private struct Match {
    enum Kind: Equatable {
        case full
        case withoutYear
        case weekday(Int)
        /// Days from the day of writing: 1 is "tomorrow".
        case relative(Int)
        case time
    }

    let kind: Kind
    /// On the reader's clock, whatever the system's is.
    let date: Date
    let duration: TimeInterval
    let hasTime: Bool
    let weekday: Int?
    /// "Your parcel was sent today" is no appointment. "Today at 15:00" is one.
    var needsTime = false

    var isTimeOnly: Bool { kind == .time }

    /// Nil for what looks like a date and is not one, or is one of several.
    init?(_ result: NSTextCheckingResult, in line: String, calendar: Calendar) {
        // A time without a zone is read on the system's clock.
        let system = Calendar.gregorian(.current)
        guard var found = result.date, let range = Range(result.range, in: line) else { return nil }
        let text = String(line[range])
        let words = Self.words(in: text)
        var duration = result.duration
        if let first = words.first, duration > 0,
            DateWords.until.contains(first) || DateWords.day.contains(first) && duration >= 86_400
        {
            // "Until 14 January" is found as a stretch from this moment to then. The text names its end.
            found += duration
            duration = 0
        }
        guard
            let date = result.timeZone == nil
                ? calendar.date(from: system.dateComponents([.year, .month, .day, .hour, .minute], from: found))
                : found
        else { return nil }
        let numbers = Self.numbers(in: text)
        self.date = date
        self.duration = duration
        weekday = words.lazy.compactMap { DateWords.weekdays[$0] }.first
        let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
        // Noon is also what the detector says when there is no time.
        let saysNoon = Self.saysNoon(text, words: words)
        let isTimed = parts.hour != 12 || parts.minute != 0 || saysNoon
        let hasMonth = words.contains(where: DateWords.months.contains)
        let digits = hasMonth ? nil : Self.numericDate(in: text, day: parts.day, month: parts.month)

        if hasMonth || digits != nil {
            if let digits {
                // "24/7": nothing says that this is a date.
                if words.isEmpty, numbers.count < 3 { return nil }
                if Self.isAmbiguous(digits) { return nil }
            }
            if Self.isVersion(line[..<range.lowerBound]) { return nil }
            let hasYear = numbers.contains { $0.count == 4 } || digits.map { Self.numbers(in: $0).count == 3 } == true
            kind = hasYear ? .full : .withoutYear
            // Day, month and year are spoken for. A number left over is a clock's.
            let taken = (hasMonth ? 1 : 2) + (hasYear ? 1 : 0) + (duration >= 86_400 ? 1 : 0)
            hasTime = isTimed && numbers.count > taken || saysNoon
            return
        }
        hasTime = isTimed && !numbers.isEmpty || saysNoon
        if let weekday {
            guard !Self.isRepeatedOrPast(around: range, in: line) else { return nil }
            kind = .weekday(weekday)
            return
        }
        let days =
            system.dateComponents(
                [.day], from: system.startOfDay(for: .now), to: system.startOfDay(for: found)
            ).day ?? 0
        if words.contains(where: DateWords.today.contains) {
            kind = .relative(0)
            needsTime = true
        } else if days > 0, words.contains(where: { !DateWords.clock.contains($0) }) {
            // "Guten Morgen" and "Morgen zusammen" greet; "morgen" and "Morgen um 10" name a day.
            if text == "Morgen" { return nil }
            kind = .relative(days)
        } else if hasTime, days >= 0 {
            kind = .time
        } else {
            return nil
        }
    }

    // MARK: Reading the text

    private static func words(in text: String) -> [String] {
        text.lowercased().split { !$0.isLetter }.map(String.init)
    }

    private static func numbers(in text: String) -> [String] {
        text.split { !$0.isNumber }.map(String.init)
    }

    /// The part of the text that is the date, when it is written in digits. "9.30 Uhr" is not.
    private static func numericDate(in text: String, day: Int?, month: Int?) -> String? {
        let pattern = #"\d{1,4}[./-]\d{1,2}[./-]\d{2,4}|\d{1,2}[./]\d{1,2}"#
        guard let range = text.range(of: pattern, options: .regularExpression), let day, let month else { return nil }
        let values = numbers(in: String(text[range])).compactMap { Int($0) }
        return values.contains(day) && values.contains(month) ? String(text[range]) : nil
    }

    private static func saysNoon(_ text: String, words: [String]) -> Bool {
        words.contains(where: DateWords.noon.contains)
            || text.range(
                of: #"\b12\s*([:.h]\s*00|uhr|pm|h\b)|(at|um|à|from|von|de)\s+12\b"#,
                options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// 03/04 is April in Paris and March in Boston. A dot is always day first, and a year in front
    /// is always followed by the month.
    private static func isAmbiguous(_ date: String) -> Bool {
        let numbers = date.split { !$0.isNumber }.compactMap { Int($0) }
        guard date.contains("/"), numbers.count >= 2, numbers[0] <= 12, numbers[1] <= 12 else { return false }
        return numbers[0] != numbers[1]
    }

    private static func isVersion(_ before: Substring) -> Bool {
        before.range(of: #"(version|release|build|v|ver)\.?\s*$"#, options: [.regularExpression, .caseInsensitive])
            != nil
    }

    /// "Every Thursday" is many days, "last Friday" is over, and nobody agrees on "next Friday".
    private static func isRepeatedOrPast(around range: Range<String.Index>, in line: String) -> Bool {
        let inside = words(in: String(line[range]))
        let before = words(in: String(line[..<range.lowerBound])).suffix(2)
        let after = words(in: String(line[range.upperBound...])).prefix(1)
        return (inside + before).contains { word in DateWords.vagueBefore.contains(where: word.hasPrefix) }
            || (inside + after).contains(where: DateWords.vagueAfter.contains)
    }
}

extension Calendar {
    /// Letters are dated in this one, also where the reader's own is another.
    fileprivate nonisolated static func gregorian(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
}

/// The words that tell the kinds apart, in the languages the detector was tried with. A word that is
/// missing costs a chip and never a wrong one, except for the vague ones.
nonisolated private enum DateWords {
    private static let locales = ["en", "de", "fr"].map(Locale.init(identifier:))

    static let months: Set<String> = {
        var words = Set<String>()
        for locale in locales {
            for names in [formatter(locale).monthSymbols, formatter(locale).shortMonthSymbols] {
                words.formUnion((names ?? []).map(word))
            }
        }
        return words.union(["sept", "mrz", "jän", "jänner"])
    }()

    static let weekdays: [String: Int] = {
        var words: [String: Int] = [:]
        for locale in locales {
            for names in [formatter(locale).weekdaySymbols, formatter(locale).shortWeekdaySymbols] {
                for (index, name) in (names ?? []).enumerated() { words[word(name)] = index + 1 }
            }
        }
        // Short for Tuesday and for March.
        words["mar"] = nil
        return words
    }()

    static let today: Set<String> = [
        "today", "tonight", "this", "heute", "aujourd", "soir", "matin", "midi", "abend", "evening", "afternoon",
    ]
    static let day: Set<String> = ["today", "heute", "aujourd"]
    /// These name an end, and the detector gives them a beginning.
    static let until: Set<String> = ["until", "till", "through", "before", "due", "bis", "jusqu", "avant"]
    static let noon: Set<String> = ["noon", "mittag", "mittags", "midi"]
    /// What stands around a time and names no day.
    static let clock: Set<String> = [
        "at", "am", "pm", "a", "m", "p", "from", "to", "until", "till", "o", "clock", "um", "uhr", "von", "bis", "ab",
        "à", "de", "h", "heures", "heure", "et", "gmt", "utc", "cet", "cest", "mez", "mesz", "est", "edt", "pst", "pdt",
        "bst", "z", "noon", "mittag", "mittags", "midnight", "mitternacht", "minuit",
    ]
    static let vagueBefore = [
        "every", "each", "last", "past", "next", "jede", "letzt", "vergangen", "vorig", "nächst", "chaque", "tous",
    ]
    static let vagueAfter: Set<String> = ["prochain", "dernier", "passé"]

    private static func formatter(_ locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        return formatter
    }

    private static func word(_ name: String) -> String { name.lowercased().filter(\.isLetter) }
}
