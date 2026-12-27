// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// The hours of a week that can be booked, on a clock in ``zoneId``.
///
/// The server keeps each stretch as two moments of some day and reads only their time of day. Here
/// they are what a person says, minutes after midnight, and go back as the moments they came as
/// unless they were changed.
nonisolated struct WeeklyHours: Hashable, Sendable {
    typealias Weekday = AppointmentAvailability.Weekday

    struct Stretch: Hashable, Sendable, Identifiable {
        let id: UUID
        var start: Int
        /// More than a day when it ends after the midnight that follows ``start``.
        fileprivate(set) var end: Int
        fileprivate var slot: AppointmentAvailability.Slot?

        init(start: Int, end: Int) {
            id = UUID()
            self.start = start
            self.end = end
        }

        fileprivate init(_ slot: AppointmentAvailability.Slot, in calendar: Calendar) {
            let minutes = WeeklyHours.minutes(slot, calendar)
            self.init(start: minutes.start, end: minutes.end)
            self.slot = slot
            passesMidnight = end >= WeeklyHours.day
        }

        /// Whether it came as hours into the next day. The server takes those, as it takes any two moments
        /// in their order, so they are not for this form to refuse.
        fileprivate var passesMidnight = false

        /// What the clock says at the end.
        var endOfClock: Int { end % WeeklyHours.day }

        /// From a clock, which does not say the day. An end that is not after the start is the user's
        /// mistake, unless these hours went into the next day all along.
        mutating func setEnd(_ minute: Int) {
            guard minute != endOfClock else { return }
            end = passesMidnight && minute <= start ? minute + WeeklyHours.day : minute
        }

        var isForward: Bool { start < end }
    }

    private static let day = 24 * 60

    var zoneId: String
    private(set) var days: [Weekday: [Stretch]]

    /// The web client's: Monday to Friday, nine to five.
    static func usual(in zone: TimeZone) -> WeeklyHours {
        let working: [Weekday] = [.monday, .tuesday, .wednesday, .thursday, .friday]
        return WeeklyHours(
            zoneId: zone.identifier,
            days: Dictionary(uniqueKeysWithValues: working.map { ($0, [Stretch(start: 540, end: 1_020)]) }))
    }

    init(zoneId: String, days: [Weekday: [Stretch]]) {
        self.zoneId = zoneId
        self.days = days.filter { !$0.value.isEmpty }
    }

    init(_ availability: AppointmentAvailability) {
        let calendar = Self.calendar(availability.timezoneId)
        self.init(
            zoneId: availability.timezoneId, days: availability.slots.mapValues { $0.map { Stretch($0, in: calendar) } }
        )
    }

    func stretches(_ day: Weekday) -> [Stretch] { days[day] ?? [] }
    var isEmpty: Bool { days.isEmpty }

    mutating func add(to day: Weekday) {
        // After the last one, so that a second stretch is an afternoon and not the same hours again.
        let last = stretches(day).map(\.end).max()
        let start = last.map { min($0 + 60, 1_380) } ?? 540
        days[day, default: []].append(Stretch(start: start, end: last == nil ? 1_020 : min(start + 120, 1_439)))
    }

    mutating func remove(_ stretch: Stretch.ID, from day: Weekday) {
        days[day]?.removeAll { $0.id == stretch }
        if days[day]?.isEmpty == true { days[day] = nil }
    }

    mutating func change(_ stretch: Stretch.ID, on day: Weekday, _ edit: (inout Stretch) -> Void) {
        guard var stretches = days[day], let index = stretches.firstIndex(where: { $0.id == stretch }) else { return }
        edit(&stretches[index])
        days[day] = stretches
    }

    /// Hours that end before they start, which the server would refuse. Never any that it has.
    func isWrong(_ stretch: Stretch) -> Bool {
        !stretch.isForward && Self.untouched(stretch, Self.calendar(zoneId)) == nil
    }

    /// The first day with some.
    var wrongDay: Weekday? {
        Weekday.allCases.first { stretches($0).contains(where: isWrong) }
    }

    /// As the server wants it. New hours are written as a day from `today` on.
    func availability(today: Date) -> AppointmentAvailability {
        let calendar = Self.calendar(zoneId)
        return AppointmentAvailability(
            timezoneId: zoneId,
            slots: days.mapValues { $0.map { Self.slot($0, from: today, calendar) } })
    }

    // MARK: - Moments

    private static func slot(_ stretch: Stretch, from today: Date, _ calendar: Calendar) -> AppointmentAvailability.Slot
    {
        if let slot = untouched(stretch, calendar) { return slot }
        var slot = AppointmentAvailability.Slot(start: 0, end: 0)
        // A clock that is put forward has no 02:30 that day. The next day has.
        for offset in 0..<3 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            slot = .init(start: moment(stretch.start, on: day, calendar), end: moment(stretch.end, on: day, calendar))
            if minutes(slot, calendar) == (stretch.start, stretch.end) { break }
        }
        return slot
    }

    /// The moments it came as, where they still say the same.
    private static func untouched(_ stretch: Stretch, _ calendar: Calendar) -> AppointmentAvailability.Slot? {
        guard let slot = stretch.slot, minutes(slot, calendar) == (stretch.start, stretch.end) else { return nil }
        return slot
    }

    private static func moment(_ minute: Int, on day: Date, _ calendar: Calendar) -> Int {
        // By days and not by hours: the day in between may have 23 or 25 of them.
        let day = calendar.date(byAdding: .day, value: minute / Self.day, to: day) ?? day
        var parts = calendar.dateComponents([.year, .month, .day], from: day)
        parts.hour = minute % Self.day / 60
        parts.minute = minute % 60
        return Int((calendar.date(from: parts) ?? day).timeIntervalSince1970)
    }

    /// Both on the clock, the end counted from the midnight before the start.
    private static func minutes(
        _ slot: AppointmentAvailability.Slot, _ calendar: Calendar
    ) -> (start: Int, end: Int) {
        let (start, end) = (
            Date(timeIntervalSince1970: TimeInterval(slot.start)), Date(timeIntervalSince1970: TimeInterval(slot.end))
        )
        func clock(_ date: Date) -> Int {
            calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        }
        let days =
            calendar.dateComponents(
                [.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: end)
            ).day ?? 0
        return (clock(start), clock(end) + days * day)
    }

    private static func calendar(_ zoneId: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zoneId) ?? .gmt
        return calendar
    }
}
