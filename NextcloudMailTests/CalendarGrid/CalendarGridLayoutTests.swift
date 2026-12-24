// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing

@testable import NextcloudMail

@Suite("Calendar grid: time axis layout")
struct TimeGridLayoutTests {
    @Test func tenOverlappingEventsGetTenColumns() throws {
        let grid = try GridFixture()
        let items = try (0..<10).map { try grid.item("e\($0)", "2027-01-14 10:0\($0)", "2027-01-14 12:00") }
        let placed = grid.placements(items, grid.dates.columns(for: .day, containing: items[0].start))
        #expect(placed.count == 10)
        #expect(Set(placed.map(\.column)) == Set(0..<10))
        #expect(placed.allSatisfy { $0.columnCount == 10 && $0.columnSpan == 1 })
        // Every pair overlaps in time, so no two may share a point on screen.
        let frames = placed.map { TimeGridSurface.frame(of: $0, dayWidth: 700, hourHeight: 40) }
        for (index, frame) in frames.enumerated() {
            for other in frames[(index + 1)...] {
                #expect(frame.intersection(other).width < 0.001)
            }
        }
    }

    @Test func touchingEventsDoNotShareTheWidth() throws {
        let grid = try GridFixture()
        let items = [
            try grid.item("a", "2027-01-14 09:00", "2027-01-14 10:00"),
            try grid.item("b", "2027-01-14 10:00", "2027-01-14 11:00"),
        ]
        let placed = grid.placements(items, grid.dates.columns(for: .day, containing: items[0].start))
        #expect(placed.allSatisfy { $0.columnCount == 1 })
    }

    /// b and c follow each other beside a; d, alone beside the end of a, may use both columns.
    @Test func anEventWidensIntoFreeColumns() throws {
        let grid = try GridFixture()
        let items = [
            try grid.item("a", "2027-01-14 09:00", "2027-01-14 13:00"),
            try grid.item("b", "2027-01-14 09:00", "2027-01-14 10:00"),
            try grid.item("c", "2027-01-14 09:30", "2027-01-14 10:30"),
            try grid.item("d", "2027-01-14 11:00", "2027-01-14 12:00"),
        ]
        let placed = grid.placements(items, grid.dates.columns(for: .day, containing: items[0].start))
        let d = try #require(placed.first { $0.item.id == "d" })
        #expect(d.column == 1)
        #expect(d.columnSpan == 2)
        #expect(d.columnCount == 3)
    }

    @Test func anEventCrossingMidnightIsInBothDays() throws {
        let grid = try GridFixture()
        let item = try grid.item("late", "2027-01-14 23:00", "2027-01-15 01:30")
        let placed = grid.placements([item], grid.dates.week(containing: item.start))
        try #require(placed.count == 2)
        #expect(placed.map(\.day) == [3, 4])
        #expect(placed.map(\.startMinute) == [1_380, 0])
        #expect(placed.map(\.endMinute) == [1_440, 90])
        #expect(placed.map(\.continuesBefore) == [false, true])
        #expect(placed.map(\.continuesAfter) == [true, false])
    }

    @Test func endingAtMidnightDoesNotReachTheNextDay() throws {
        let grid = try GridFixture()
        let item = try grid.item("late", "2027-01-14 23:00", "2027-01-15 00:00")
        let placed = grid.placements([item], grid.dates.week(containing: item.start))
        #expect(placed.map(\.day) == [3])
        #expect(placed.first?.continuesAfter == false)
    }

    /// Two short events five minutes apart are drawn taller than they are, and so overlap.
    @Test func shortEventsAreSeparatedByWhatIsDrawn() throws {
        let grid = try GridFixture()
        let items = [
            try grid.item("a", "2027-01-14 09:00", "2027-01-14 09:05"),
            try grid.item("b", "2027-01-14 09:05", "2027-01-14 09:10"),
        ]
        let placed = grid.placements(
            items, grid.dates.columns(for: .day, containing: items[0].start), minimumMinutes: 24)
        #expect(placed.map(\.columnCount) == [2, 2])
    }

    @Test func anEventWithoutLengthAtTheEndOfTheDayStaysInside() throws {
        let grid = try GridFixture()
        let item = try grid.item("a", "2027-01-14 23:55", "2027-01-14 23:55")
        let placed = try #require(
            grid.placements([item], grid.dates.columns(for: .day, containing: item.start), minimumMinutes: 30).first)
        #expect(placed.startMinute == 1_410)
        #expect(placed.endMinute == 1_440)
    }

    @Test func aTimedEventOfADayGoesWithTheAllDayBars() throws {
        let grid = try GridFixture()
        let item = try grid.item("trip", "2027-01-14 09:00", "2027-01-16 17:00")
        #expect(grid.placements([item], grid.dates.week(containing: item.start)).isEmpty)
        let row = DayRowLayout(items: [item], days: grid.dates.week(containing: item.start), maximumLanes: nil)
        #expect(row.visible.first?.days == 3...5)
    }

    // MARK: Daylight saving

    /// Berlin, 28 March 2027: 02:00 to 03:00 does not exist.
    @Test func aDayOf23HoursKeepsTheWallClock() throws {
        let grid = try GridFixture()
        let day = CalendarGridDay(containing: try grid.date("2027-03-28 12:00"), calendar: grid.calendar)
        #expect(day.end.timeIntervalSince(day.start) == 23 * 3_600)
        let items = [
            try grid.item("over the gap", "2027-03-28 01:30", "2027-03-28 03:30"),
            try grid.item("noon", "2027-03-28 12:00", "2027-03-28 13:00"),
        ]
        #expect(items[0].end.timeIntervalSince(items[0].start) == 3_600)
        let placed = grid.placements(items, [day])
        #expect(placed.map(\.startMinute) == [90, 720])
        #expect(placed.map(\.endMinute) == [210, 780])
        #expect(CalendarGridClock(calendar: grid.calendar).missingMinutes(in: day) == 120..<180)
    }

    /// Berlin, 31 October 2027: 02:00 to 03:00 happens twice.
    @Test func aDayOf25HoursKeepsTheWallClock() throws {
        let grid = try GridFixture()
        let day = CalendarGridDay(containing: try grid.date("2027-10-31 12:00"), calendar: grid.calendar)
        #expect(day.end.timeIntervalSince(day.start) == 25 * 3_600)
        let first = try grid.date("2027-10-31 02:30")
        var both = try grid.item("both halves", "2027-10-31 02:30", "2027-10-31 02:30")
        both.end = first.addingTimeInterval(3_600)
        var backwards = try grid.item("backwards", "2027-10-31 02:45", "2027-10-31 02:45")
        backwards.end = backwards.start.addingTimeInterval(1_800)
        let noon = try grid.item("noon", "2027-10-31 12:00", "2027-10-31 13:00")
        let placed = Dictionary(
            uniqueKeysWithValues: grid.placements([both, backwards, noon], [day]).map { ($0.item.id, $0) })
        // It ends at the 02:30 it started at, one hour later: nothing to measure on the wall
        // clock, so the minimum is drawn.
        #expect(placed["both halves"]?.startMinute == 150)
        #expect(placed["both halves"]?.endMinute == 165)
        // From the first 02:45 to the second 02:15: drawn at its real length.
        #expect(placed["backwards"]?.startMinute == 165)
        #expect(placed["backwards"]?.endMinute == 195)
        #expect(placed["noon"]?.startMinute == 720)
        #expect(placed["noon"]?.endMinute == 780)
        #expect(CalendarGridClock(calendar: grid.calendar).missingMinutes(in: day) == nil)
    }

    /// Beirut starts daylight saving at midnight, so that day begins at 01:00.
    @Test func aDayWithoutMidnightStartsAtItsFirstHour() throws {
        let grid = try GridFixture(zone: "Asia/Beirut")
        let day = CalendarGridDay(containing: try grid.date("2027-03-28 12:00"), calendar: grid.calendar)
        #expect(day.end.timeIntervalSince(day.start) == 23 * 3_600)
        #expect(CalendarGridClock(calendar: grid.calendar).missingMinutes(in: day) == 0..<60)
        let placed = grid.placements([try grid.item("noon", "2027-03-28 12:00", "2027-03-28 13:00")], [day])
        #expect(placed.first?.startMinute == 720)
    }
}

@Suite("Calendar grid: rows of days")
struct DayRowLayoutTests {
    @Test func aMultiDayEventOverAWeekendContinuesInTheNextWeek() throws {
        let grid = try GridFixture()
        // Friday to Tuesday.
        let item = try grid.item("trip", "2027-01-15", "2027-01-20", allDay: true)
        let weeks = grid.dates.monthWeeks(containing: item.start)
        let bars = weeks.map { DayRowLayout(items: [item], days: $0, maximumLanes: nil).visible }.filter { !$0.isEmpty }
        try #require(bars.count == 2)
        #expect(bars[0].first?.days == 4...6)
        #expect(bars[0].first?.continuesBefore == false)
        #expect(bars[0].first?.continuesAfter == true)
        #expect(bars[1].first?.days == 0...1)
        #expect(bars[1].first?.continuesBefore == true)
        #expect(bars[1].first?.continuesAfter == false)
    }

    @Test func hiddenWeekendsClipTheBarAndDropWhatIsOnlyThere() throws {
        let grid = try GridFixture(showsWeekends: false)
        let days = grid.dates.week(containing: try grid.date("2027-01-15"))
        #expect(days.count == 5)
        let items = [
            try grid.item("trip", "2027-01-15", "2027-01-20", allDay: true),
            try grid.item("saturday", "2027-01-16", "2027-01-17", allDay: true),
        ]
        let row = DayRowLayout(items: items, days: days, maximumLanes: nil)
        #expect(row.visible.map(\.item.id) == ["trip"])
        #expect(row.visible.first?.days == 4...4)
        #expect(row.visible.first?.continuesAfter == true)
    }

    /// A week that starts on Sunday has its weekend at both ends; one that starts on Monday with
    /// Friday and Saturday off has it in the middle, and the bar has to stay whole across it.
    @Test func aBarStaysWholeOverAWeekendInTheMiddleOfTheRow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "ar_EG")
        calendar.timeZone = .gmt
        calendar.firstWeekday = 2
        let dates = CalendarGridDates(CalendarGridConfiguration(calendar: calendar, showsWeekends: false))
        let thursday = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 14)))
        let days = dates.week(containing: thursday)
        #expect(days.count == 5)
        let item = CalendarGridItem(
            id: "trip", title: "", start: thursday, end: thursday.addingTimeInterval(4 * 86_400), isAllDay: true,
            color: .black)
        let row = DayRowLayout(items: [item], days: days, maximumLanes: nil)
        #expect(row.visible.first?.days == 3...4)
        #expect(row.visible.first?.continuesAfter == false)
    }

    @Test func moreThanFitsBecomesACount() throws {
        let grid = try GridFixture()
        let days = grid.dates.week(containing: try grid.date("2027-01-14"))
        let items = try (0..<6).map { try grid.item("e\($0)", "2027-01-14 1\($0):00", "2027-01-14 1\($0):30") }
        let row = DayRowLayout(items: items, days: days, maximumLanes: 4)
        #expect(row.visible.map(\.item.id) == ["e0", "e1", "e2"])
        #expect(row.hiddenCounts == [0, 0, 0, 3, 0, 0, 0])
        #expect(row.items(onDay: 3).count == 6)
        // Exactly what fits needs no "+N more".
        #expect(DayRowLayout(items: items, days: days, maximumLanes: 6).hiddenCounts.allSatisfy { $0 == 0 })
    }

    /// Hiding a long bar on its full day has to make room for "+1" on its other days too.
    @Test func everyDayAccountsForEveryEvent() throws {
        let grid = try GridFixture()
        let days = grid.dates.week(containing: try grid.date("2027-01-14"))
        var items = [try grid.item("long", "2027-01-13", "2027-01-16", allDay: true)]
        items += try (0..<3).map { try grid.item("wed\($0)", "2027-01-13", "2027-01-14", allDay: true) }
        items += try (0..<2).map { try grid.item("mon\($0)", "2027-01-11", "2027-01-15", allDay: true) }
        items += try (0..<3).map { try grid.item("fri\($0)", "2027-01-15", "2027-01-16", allDay: true) }
        for lanes in 1...6 {
            let row = DayRowLayout(items: items, days: days, maximumLanes: lanes)
            for day in days.indices {
                let bars = row.visible.filter { $0.days.contains(day) }
                #expect(bars.count + row.hiddenCounts[day] == row.items(onDay: day).count)
                let free = lanes - (row.hiddenCounts[day] > 0 ? 1 : 0)
                #expect(bars.allSatisfy { $0.lane < free }, "lanes \(lanes), day \(day)")
                #expect(Set(bars.map(\.lane)).count == bars.count)
            }
        }
    }
}

@Suite("Calendar grid: dates")
struct CalendarGridDatesTests {
    @Test func theFirstWeekdayIsTheCalendars() throws {
        let monday = try GridFixture(firstWeekday: 2)
        let sunday = try GridFixture(firstWeekday: 1)
        let date = try monday.date("2027-01-14")
        #expect(monday.dates.week(containing: date).first?.start == (try monday.date("2027-01-11")))
        #expect(sunday.dates.week(containing: date).first?.start == (try sunday.date("2027-01-10")))
    }

    @Test func aMonthIsWholeWeeks() throws {
        let grid = try GridFixture()
        let weeks = grid.dates.monthWeeks(containing: try grid.date("2027-01-14"))
        #expect(weeks.count == 5)
        #expect(weeks.allSatisfy { $0.count == 7 })
        #expect(weeks.first?.first?.start == (try grid.date("2026-12-28")))
        // February 2027 starts on a Monday and has 28 days.
        #expect(grid.dates.monthWeeks(containing: try grid.date("2027-02-10")).count == 4)
    }

    @Test func theYearListIsTwelveMonthsFromTheDatesMonth() throws {
        let grid = try GridFixture()
        let interval = grid.dates.interval(for: .yearList, containing: try grid.date("2027-03-14"))
        #expect(interval.start == (try grid.date("2027-03-01")))
        #expect(interval.end == (try grid.date("2028-03-01")))
    }

    @Test func yearMarksCountEveryDayOfAnEvent() throws {
        let grid = try GridFixture()
        let months = grid.dates.months(inYearOf: try grid.date("2027-06-01"))
        #expect(months.count == 12)
        let marks = YearMarks(
            items: [
                try grid.item("over new year", "2026-12-30", "2027-01-03", allDay: true),
                try grid.item("late", "2027-03-27 23:00", "2027-03-28 04:00"),
            ], months: months, calendar: grid.calendar)
        func count(_ day: String) throws -> Int {
            marks[CalendarGridDay(containing: try grid.date(day), calendar: grid.calendar)].count
        }
        #expect(try count("2027-01-01") == 1)
        #expect(try count("2027-01-02") == 1)
        #expect(try count("2027-01-03") == 0)
        #expect(try count("2027-03-27") == 1)
        #expect(try count("2027-03-28") == 1)
        #expect(try count("2027-03-29") == 0)
    }

    @Test func aListRepeatsAnEventUnderEachOfItsDays() throws {
        let grid = try GridFixture()
        let date = try grid.date("2027-01-14")
        let sections = ListGridSections(
            items: [
                try grid.item("timed", "2027-01-15 09:00", "2027-01-15 10:00"),
                try grid.item("trip", "2027-01-14", "2027-01-16", allDay: true),
            ], interval: grid.dates.interval(for: .list, containing: date), calendar: grid.calendar
        ).sections
        #expect(sections.map { $0.items.map(\.id) } == [["trip"], ["trip", "timed"]])
    }
}
