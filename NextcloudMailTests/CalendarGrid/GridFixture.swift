// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NextcloudUI
import Testing

@testable import NextcloudMail

/// Fixed calendars and short ways to write dates and events.
struct GridFixture {
    let calendar: Calendar
    let dates: CalendarGridDates

    init(zone: String = "Europe/Berlin", firstWeekday: Int = 2, showsWeekends: Bool = true) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_GB")
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        calendar.firstWeekday = firstWeekday
        calendar.minimumDaysInFirstWeek = 4
        self.calendar = calendar
        dates = CalendarGridDates(CalendarGridConfiguration(calendar: calendar, showsWeekends: showsWeekends))
    }

    /// `"2027-01-14 10:00"`, or just the date.
    func date(_ text: String) throws -> Date {
        let numbers = text.split(whereSeparator: { "- :".contains($0) }).compactMap { Int($0) }
        var parts = DateComponents(year: numbers[0], month: numbers[1], day: numbers[2])
        parts.hour = numbers.count > 3 ? numbers[3] : 0
        parts.minute = numbers.count > 4 ? numbers[4] : 0
        return try #require(calendar.date(from: parts))
    }

    func item(_ id: String, _ start: String, _ end: String, allDay: Bool = false) throws -> CalendarGridItem {
        CalendarGridItem(
            id: id, title: id, start: try date(start), end: try date(end), isAllDay: allDay,
            color: NCRGB(red8: 0, green8: 103, blue8: 158))
    }

    func range(_ start: String, _ end: String, allDay: Bool = false) throws -> CalendarGridRange {
        CalendarGridRange(start: try date(start), end: try date(end), isAllDay: allDay)
    }

    func slot(_ day: String, _ minute: Double? = nil) throws -> CalendarGridSlot {
        CalendarGridSlot(day: try date(day), minute: minute)
    }

    func editor(step: Int = 30) -> CalendarGridEditor { CalendarGridEditor(calendar: calendar, step: step) }

    func placements(
        _ items: [CalendarGridItem], _ days: [CalendarGridDay], minimumMinutes: Double = 15
    ) -> [TimeGridPlacement] {
        TimeGridLayout.placements(of: items, on: days, calendar: calendar, minimumMinutes: minimumMinutes)
    }
}
