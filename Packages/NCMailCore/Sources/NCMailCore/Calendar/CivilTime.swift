// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// Proleptic-Gregorian arithmetic on plain integers.
///
/// The recurrence engine works on "wall seconds": the clock on the wall read as if it were
/// UTC. `Foundation.Calendar` answers the same questions, but at microseconds per call, and an
/// endless rule asks thousands of them for every month shown.
enum CivilTime {
    static let secondsPerDay = 86_400
    /// 9999-12-31T23:59:59: the last moment a four-digit iCalendar year can write, and where
    /// the server stops too.
    static let lastWall = 253_402_300_799

    /// Days since 1970-01-01 (Howard Hinnant's algorithm). Day 0 or 32 rolls over, as PHP's
    /// date functions do on the server.
    static func day(year: Int, month: Int, day: Int) -> Int {
        let shifted = month <= 2 ? year - 1 : year
        let era = floorDiv(shifted, 400)
        let yearOfEra = shifted - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
    }

    static func components(ofDay day: Int) -> (year: Int, month: Int, day: Int) {
        let shifted = day + 719_468
        let era = floorDiv(shifted, 146_097)
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let marchMonth = (5 * dayOfYear + 2) / 153
        let month = marchMonth + (marchMonth < 10 ? 3 : -9)
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, dayOfYear - (153 * marchMonth + 2) / 5 + 1)
    }

    /// Monday is 0.
    static func weekday(ofDay day: Int) -> Int { floorMod(day + 3, 7) }

    static func isLeap(_ year: Int) -> Bool {
        year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    }

    static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 2: isLeap(year) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    static func floorDiv(_ value: Int, _ divisor: Int) -> Int {
        let quotient = value / divisor
        return value % divisor < 0 ? quotient - 1 : quotient
    }

    static func floorMod(_ value: Int, _ divisor: Int) -> Int {
        let remainder = value % divisor
        return remainder < 0 ? remainder + divisor : remainder
    }

    static func ceilDiv(_ value: Int, _ divisor: Int) -> Int { -floorDiv(-value, divisor) }

    /// Whole seconds of `date`, clamped so that `Date.distantFuture` and hostile values stay
    /// far away from integer overflow.
    static func seconds(_ date: Date, rounding: FloatingPointRoundingRule = .down) -> Int {
        Int(min(max(date.timeIntervalSince1970.rounded(rounding), -1e12), 1e12))
    }

    // MARK: - iCalendar text

    /// Reads `yyyyMMdd`, `yyyyMMddTHHmmss` and `yyyyMMddTHHmmssZ`. Nil for anything else.
    static func parse(_ raw: String) -> (wall: Int, hasTime: Bool, isUTC: Bool)? {
        var digits = 0
        var count = 0
        var isUTC = false
        var date = 0
        for byte in raw.utf8 {
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9") where !isUTC:
                digits = digits * 10 + Int(byte - UInt8(ascii: "0"))
                count += 1
                guard count <= 8 else { return nil }
            case UInt8(ascii: "T") where count == 8 && date == 0:
                date = digits
                digits = 0
                count = 0
            case UInt8(ascii: "Z") where date != 0 && count == 6 && !isUTC:
                isUTC = true
            default:
                return nil
            }
        }
        let hasTime = date != 0
        guard count == (hasTime ? 6 : 8) else { return nil }
        let dateDigits = hasTime ? date : digits
        let month = dateDigits / 100 % 100
        let dayOfMonth = dateDigits % 100
        guard (1...12).contains(month), (1...31).contains(dayOfMonth) else { return nil }
        var wall = day(year: dateDigits / 10_000, month: month, day: dayOfMonth) * secondsPerDay
        if hasTime {
            let (hour, minute, second) = (digits / 10_000, digits / 100 % 100, digits % 100)
            guard hour < 24, minute < 60, second <= 60 else { return nil }
            wall += hour * 3_600 + minute * 60 + second
        }
        return (wall, hasTime, isUTC)
    }

    static func dateText(_ wall: Int) -> String { text(wall, withTime: false) }

    static func dateTimeText(_ wall: Int) -> String { text(wall, withTime: true) }

    /// Digit by digit, because every occurrence carries its recurrence id as text and
    /// `String(format:)` cost more than finding the occurrence did.
    private static func text(_ wall: Int, withTime: Bool) -> String {
        let date = components(ofDay: floorDiv(wall, secondsPerDay))
        let time = floorMod(wall, secondsPerDay)
        return String(unsafeUninitializedCapacity: 15) { buffer in
            func write(_ value: Int, at position: Int, digits: Int) {
                var rest = value
                for index in stride(from: position + digits - 1, through: position, by: -1) {
                    buffer[index] = UInt8(ascii: "0") + UInt8(floorMod(rest, 10))
                    rest /= 10
                }
            }
            write(date.year, at: 0, digits: 4)
            write(date.month, at: 4, digits: 2)
            write(date.day, at: 6, digits: 2)
            guard withTime else { return 8 }
            buffer[8] = UInt8(ascii: "T")
            write(time / 3_600, at: 9, digits: 2)
            write(time / 60 % 60, at: 11, digits: 2)
            write(time % 60, at: 13, digits: 2)
            return 15
        }
    }
}
