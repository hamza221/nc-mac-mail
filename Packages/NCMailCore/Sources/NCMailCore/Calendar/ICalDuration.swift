// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

/// An RFC 5545 duration. Days and seconds stay apart because a day is a step on the calendar
/// and is 23 or 25 hours long twice a year; an hour is always an hour.
public struct ICalDuration: Sendable, Hashable {
    public var days: Int
    public var seconds: Int

    /// Both parts carry the sign: fifteen minutes earlier is `seconds: -900`.
    public init(days: Int = 0, seconds: Int = 0) {
        self.days = days
        self.seconds = seconds
    }

    public init?(_ raw: String) {
        var text = Substring(raw.uppercased())
        let sign = text.first == "-" ? -1 : 1
        if text.first == "-" || text.first == "+" { text = text.dropFirst() }
        guard text.first == "P" else { return nil }
        var days = 0
        var seconds = 0
        var inTime = false
        var digits = ""
        var parts = 0
        for character in text.dropFirst() {
            if character.isASCII && character.isNumber {
                digits.append(character)
                // Enough for a century in seconds, and never enough to overflow.
                guard digits.count <= 10 else { return nil }
                continue
            }
            if character == "T" && !inTime && digits.isEmpty {
                inTime = true
                continue
            }
            guard let value = Int(digits) else { return nil }
            digits = ""
            parts += 1
            switch (character, inTime) {
            case ("W", false): days += value * 7
            case ("D", false): days += value
            case ("H", true): seconds += value * 3_600
            case ("M", true): seconds += value * 60
            case ("S", true): seconds += value
            default: return nil
            }
        }
        guard digits.isEmpty, parts > 0 else { return nil }
        self.init(days: sign * days, seconds: sign * seconds)
    }

    public var rawValue: String {
        // One sign covers the whole value, so parts that disagree are folded into seconds.
        if days != 0 && seconds != 0 && (days < 0) != (seconds < 0) {
            return ICalDuration(seconds: days * CivilTime.secondsPerDay + seconds).rawValue
        }
        let (dayCount, time) = (abs(days), abs(seconds))
        var text = days < 0 || seconds < 0 ? "-P" : "P"
        if dayCount > 0 && dayCount % 7 == 0 && time == 0 { return text + "\(dayCount / 7)W" }
        if dayCount > 0 { text += "\(dayCount)D" }
        if time > 0 || dayCount == 0 {
            text += "T"
            if time >= 3_600 { text += "\(time / 3_600)H" }
            if time / 60 % 60 > 0 { text += "\(time / 60 % 60)M" }
            if time % 60 > 0 || time == 0 { text += "\(time % 60)S" }
        }
        return text
    }
}
