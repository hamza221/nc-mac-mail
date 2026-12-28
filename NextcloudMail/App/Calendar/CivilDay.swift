// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// A day as a date on the calendar, with no instant in it.
///
/// A day kept as the `Date` of its midnight becomes the day before when the Mac moves to an
/// earlier time zone. Everything that remembers a day keeps this and asks for the instant in the
/// zone of the moment
/// ([ADR-0204](../../../docs/decisions/0204-a-day-is-a-date-and-today-moves.md)).
nonisolated struct CivilDay: Hashable, Codable, Sendable, Comparable {
    let year: Int
    let month: Int
    let day: Int

    init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    init(_ date: Date, in zone: TimeZone) {
        let parts = Self.gregorian(zone).dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year ?? 1, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    /// The day's first instant, which is not midnight where the clocks change at midnight.
    func start(in zone: TimeZone) -> Date {
        let calendar = Self.gregorian(zone)
        let date = calendar.date(from: DateComponents(year: year, month: month, day: day))
        // Nil only for components without a year.
        return calendar.startOfDay(for: date ?? .distantPast)
    }

    static func < (first: Self, second: Self) -> Bool {
        (first.year, first.month, first.day) < (second.year, second.month, second.day)
    }

    private static func gregorian(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
}

/// The day a calendar surface shows: a certain one, or whichever is today.
///
/// The difference only shows at midnight, when a surface on today moves on and one on a chosen
/// day stays.
nonisolated enum DayAnchor: Hashable, Sendable {
    case today
    case day(CivilDay)
}
