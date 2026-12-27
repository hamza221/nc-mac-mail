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
        var end: Int
        fileprivate var slot: AppointmentAvailability.Slot?

        init(start: Int, end: Int) {
            id = UUID()
            self.start = start
            self.end = end
        }

        fileprivate init(_ slot: AppointmentAvailability.Slot, in calendar: Calendar) {
            self.init(start: WeeklyHours.minute(slot.start, calendar), end: WeeklyHours.minute(slot.end, calendar))
            self.slot = slot
        }

        /// The server finds no time in hours that are not.
        var isForward: Bool { start < end }
    }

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

    /// The first day with hours that end before they start and that the server would refuse. It has some
    /// already: hours past midnight, which it takes as moments and never offers. Those may stay.
    var wrongDay: Weekday? {
        let calendar = Self.calendar(zoneId)
        return Weekday.allCases.first {
            stretches($0).contains { !$0.isForward && Self.untouched($0, calendar) == nil }
        }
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
            if minute(slot.start, calendar) == stretch.start, minute(slot.end, calendar) == stretch.end { break }
        }
        return slot
    }

    /// The moments it came as, where they still say the same.
    private static func untouched(_ stretch: Stretch, _ calendar: Calendar) -> AppointmentAvailability.Slot? {
        guard let slot = stretch.slot, minute(slot.start, calendar) == stretch.start,
            minute(slot.end, calendar) == stretch.end
        else { return nil }
        return slot
    }

    private static func moment(_ minute: Int, on day: Date, _ calendar: Calendar) -> Int {
        var parts = calendar.dateComponents([.year, .month, .day], from: day)
        parts.hour = minute / 60
        parts.minute = minute % 60
        return Int((calendar.date(from: parts) ?? day).timeIntervalSince1970)
    }

    private static func minute(_ moment: Int, _ calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(moment)))
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    private static func calendar(_ zoneId: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zoneId) ?? .gmt
        return calendar
    }
}
