// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

#if DEBUG
import Foundation
import NextcloudUI

/// A made-up busy year. The same seed gives the same year, so a screenshot or a measurement can
/// be repeated.
nonisolated struct CalendarGridSampleYear: Sendable {
    /// SplitMix64: the system's generator cannot be seeded.
    private struct Generator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private struct Source {
        let name: String
        let color: NCRGB
        let titles: [String]
    }

    private static let sources = [
        Source(
            name: "Work", color: NCRGB(red8: 0, green8: 103, blue8: 158),
            titles: ["Stand-up", "Design review", "Supplier call", "Planning", "1:1 with Sookie", "Budget"]),
        Source(
            name: "Dragonfly Inn", color: NCRGB(red8: 191, green8: 77, blue8: 0),
            titles: ["Menu tasting", "Front desk rota", "Wedding walk-through", "Deliveries", "Staff meeting"]),
        Source(
            name: "Personal", color: NCRGB(red8: 45, green8: 123, blue8: 65),
            titles: ["Dentist", "Lunch with Rory", "Yoga", "Town meeting", "Movie night"]),
        Source(
            name: "Holidays", color: NCRGB(red8: 230, green8: 200, blue8: 60),
            titles: ["Public holiday", "School break", "Festival"]),
    ]

    let items: [CalendarGridItem]

    /// - Parameter eventsPerDay: On a working day; a weekend has a third.
    init(yearOf date: Date, calendar: Calendar, eventsPerDay: Int = 9, seed: UInt64 = 48) {
        var generator = Generator(state: seed)
        let dates = CalendarGridDates(CalendarGridConfiguration(calendar: calendar))
        var items: [CalendarGridItem] = []
        for day in dates.days(in: dates.interval(for: .year, containing: date)) {
            let count = calendar.isDateInWeekend(day.start) ? eventsPerDay / 3 : eventsPerDay
            for _ in 0..<count { items.append(Self.timed(on: day, id: items.count, calendar, &generator)) }
            if Int.random(in: 0..<4, using: &generator) == 0 {
                items.append(Self.allDay(from: day, id: items.count, calendar, &generator))
            }
        }
        self.items = items
    }

    private static func timed(
        on day: CalendarGridDay, id: Int, _ calendar: Calendar, _ generator: inout Generator
    ) -> CalendarGridItem {
        let source = sources[Int.random(in: 0..<3, using: &generator)]
        // Mostly working hours, now and then late enough to cross midnight.
        let hour = Int.random(in: 0..<20, using: &generator) == 0 ? 23 : Int.random(in: 8..<19, using: &generator)
        let minute = Int.random(in: 0..<4, using: &generator) * 15
        let minutes = [15, 30, 30, 45, 60, 60, 90, 120].randomElement(using: &generator) ?? 60
        let start = CalendarGridClock(calendar: calendar).date(minute: hour * 60 + minute, on: day.start)
        var item = CalendarGridItem(
            id: "sample-\(id)", title: source.titles.randomElement(using: &generator) ?? "", start: start,
            end: start.addingTimeInterval(Double(minutes) * 60), color: source.color, calendarName: source.name)
        item.hasAttendees = Int.random(in: 0..<3, using: &generator) == 0
        item.location = Int.random(in: 0..<3, using: &generator) == 0 ? "Dining room" : nil
        switch Int.random(in: 0..<24, using: &generator) {
        case 0: item.answer = .needsAction
        case 1: item.answer = .declined
        case 2: item.answer = .allDeclined
        case 3, 4: item.isTentative = true
        case 5, 6: item.isFree = true
        case 7: item.isCancelled = true
        case 8: item.kind = .task(isCompleted: false)
        case 9: item.kind = .task(isCompleted: true)
        case 10: item.canMove = false
        default: break
        }
        return item
    }

    private static func allDay(
        from day: CalendarGridDay, id: Int, _ calendar: Calendar, _ generator: inout Generator
    ) -> CalendarGridItem {
        let index = Int.random(in: 0..<sources.count, using: &generator)
        let source = sources[index]
        let days = [1, 1, 2, 3, 5].randomElement(using: &generator) ?? 1
        return CalendarGridItem(
            id: "sample-\(id)", title: source.titles.randomElement(using: &generator) ?? "", start: day.start,
            end: calendar.date(byAdding: .day, value: days, to: day.start) ?? day.end, isAllDay: true,
            color: source.color, calendarName: source.name, calendarOrder: index)
    }
}
#endif
