// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NextcloudUI
import Testing

@testable import NextcloudMail

@Suite("Calendar grid: moving, resizing and creating")
struct CalendarGridEditorTests {
    @Test func aRangeIsTheSameDraggedEitherWay() throws {
        let grid = try GridFixture()
        let early = try grid.slot("2027-01-14", 605)
        let late = try grid.slot("2027-01-14", 700)
        let expected = try grid.range("2027-01-14 10:00", "2027-01-14 12:00")
        #expect(grid.editor().created(from: early, to: late) == expected)
        #expect(grid.editor().created(from: late, to: early) == expected)
        let days = try grid.range("2027-01-13", "2027-01-16", allDay: true)
        #expect(grid.editor().created(from: try grid.slot("2027-01-15"), to: try grid.slot("2027-01-13")) == days)
    }

    @Test func aRangeMayRunToMidnightAndNoFurther() throws {
        let grid = try GridFixture()
        let range = grid.editor().created(
            from: try grid.slot("2027-01-14", 1_390), to: try grid.slot("2027-01-14", 1_440))
        #expect(range == (try grid.range("2027-01-14 23:00", "2027-01-15 00:00")))
    }

    @Test func movingKeepsTheLengthAndTheOddMinutes() throws {
        let grid = try GridFixture()
        let item = try grid.item("a", "2027-01-14 10:10", "2027-01-14 11:00")
        let moved = grid.editor().moved(
            item, from: try grid.slot("2027-01-14", 620), to: try grid.slot("2027-01-16", 740))
        #expect(moved == (try grid.range("2027-01-16 12:10", "2027-01-16 13:00")))
    }

    @Test func movingAboveMidnightReachesThePreviousDay() throws {
        let grid = try GridFixture()
        let item = try grid.item("a", "2027-01-14 00:30", "2027-01-14 02:30")
        let moved = grid.editor().moved(
            item, from: try grid.slot("2027-01-14", 120), to: try grid.slot("2027-01-14", 60))
        #expect(moved == (try grid.range("2027-01-13 23:30", "2027-01-14 01:30")))
    }

    /// The day before to the night the clocks go forward: same wall-clock start, same length.
    @Test func movingOntoADaylightSavingDay() throws {
        let grid = try GridFixture()
        let item = try grid.item("a", "2027-03-27 01:30", "2027-03-27 02:30")
        let moved = grid.editor().moved(
            item, from: try grid.slot("2027-03-27", 100), to: try grid.slot("2027-03-28", 100))
        #expect(moved.start == (try grid.date("2027-03-28 01:30")))
        #expect(moved.end.timeIntervalSince(moved.start) == 3_600)
        #expect(moved.end == (try grid.date("2027-03-28 03:30")))
        // Whole days across the change stay whole days.
        let trip = try grid.item("trip", "2027-03-26", "2027-03-28", allDay: true)
        let later = grid.editor().moved(trip, from: try grid.slot("2027-03-26"), to: try grid.slot("2027-03-27"))
        #expect(later == (try grid.range("2027-03-27", "2027-03-29", allDay: true)))
    }

    @Test func aTimedEventMovedInAMonthKeepsItsTime() throws {
        let grid = try GridFixture()
        let item = try grid.item("a", "2027-03-26 09:15", "2027-03-26 10:00")
        let moved = grid.editor().moved(item, from: try grid.slot("2027-03-26"), to: try grid.slot("2027-03-29"))
        #expect(moved == (try grid.range("2027-03-29 09:15", "2027-03-29 10:00")))
    }

    @Test func changingBetweenAllDayAndTimedNeedsPermission() throws {
        let grid = try GridFixture()
        var timed = try grid.item("a", "2027-01-14 09:00", "2027-01-14 09:30")
        var allDay = try grid.item("b", "2027-01-14", "2027-01-16", allDay: true)
        let bar = try grid.slot("2027-01-15")
        let axis = try grid.slot("2027-01-14", 550)
        #expect(
            grid.editor().moved(timed, from: axis, to: bar)
                == (try grid.range("2027-01-15", "2027-01-16", allDay: true)))
        #expect(
            grid.editor().moved(allDay, from: bar, to: axis) == (try grid.range("2027-01-14 09:00", "2027-01-14 10:00"))
        )
        timed.canChangeAllDay = false
        allDay.canChangeAllDay = false
        #expect(
            grid.editor().moved(timed, from: axis, to: bar) == (try grid.range("2027-01-15 09:00", "2027-01-15 09:30")))
        #expect(
            grid.editor().moved(allDay, from: bar, to: axis)
                == (try grid.range("2027-01-13", "2027-01-15", allDay: true)))
    }

    @Test func resizingStopsAtOneStep() throws {
        let grid = try GridFixture()
        let item = try grid.item("a", "2027-01-14 10:00", "2027-01-14 11:00")
        let editor = grid.editor()
        let top = try grid.slot("2027-01-14", 600)
        let bottom = try grid.slot("2027-01-14", 660)
        #expect(
            editor.resized(item, edge: .end, from: bottom, to: try grid.slot("2027-01-14", 725))
                == (try grid.range("2027-01-14 10:00", "2027-01-14 12:00")))
        #expect(
            editor.resized(item, edge: .start, from: top, to: try grid.slot("2027-01-14", 540))
                == (try grid.range("2027-01-14 09:00", "2027-01-14 11:00")))
        #expect(
            editor.resized(item, edge: .end, from: bottom, to: try grid.slot("2027-01-14", 0))
                == (try grid.range("2027-01-14 10:00", "2027-01-14 10:30")))
        #expect(
            editor.resized(item, edge: .start, from: top, to: try grid.slot("2027-01-14", 1_400))
                == (try grid.range("2027-01-14 10:30", "2027-01-14 11:00")))
    }

    @Test func resizingABarStopsAtOneDay() throws {
        let grid = try GridFixture()
        let item = try grid.item("a", "2027-01-14", "2027-01-16", allDay: true)
        let editor = grid.editor()
        #expect(
            editor.resized(item, edge: .end, from: try grid.slot("2027-01-15"), to: try grid.slot("2027-01-17"))
                == (try grid.range("2027-01-14", "2027-01-18", allDay: true)))
        #expect(
            editor.resized(item, edge: .end, from: try grid.slot("2027-01-15"), to: try grid.slot("2027-01-11"))
                == (try grid.range("2027-01-14", "2027-01-15", allDay: true)))
    }

    /// An event ending at midnight ends on the next day's first minute; its end is pulled from
    /// the bottom of its own day.
    @Test func resizingAnEndAtMidnight() throws {
        let grid = try GridFixture()
        let item = try grid.item("a", "2027-01-14 22:00", "2027-01-15 00:00")
        let range = grid.editor().resized(
            item, edge: .end, from: try grid.slot("2027-01-14", 1_438), to: try grid.slot("2027-01-14", 1_380))
        #expect(range == (try grid.range("2027-01-14 22:00", "2027-01-14 23:00")))
    }
}

@Suite("Calendar grid: keyboard cursor")
struct CalendarGridCursorTests {
    @Test func arrowsMoveAndShiftExtends() throws {
        let grid = try GridFixture()
        var cursor = CalendarGridCursor(at: try grid.slot("2027-01-14", 600))
        cursor = cursor.moved(.down, extending: false, dayOnly: false, step: 30, dates: grid.dates)
        cursor = cursor.moved(.down, extending: true, dayOnly: false, step: 30, dates: grid.dates)
        #expect(
            grid.editor().created(from: cursor.anchor, to: cursor.head)
                == (try grid.range("2027-01-14 10:30", "2027-01-14 11:30")))
        // Back past where it started: the anchor holds and the range turns over.
        for _ in 0..<2 { cursor = cursor.moved(.up, extending: true, dayOnly: false, step: 30, dates: grid.dates) }
        #expect(
            grid.editor().created(from: cursor.anchor, to: cursor.head)
                == (try grid.range("2027-01-14 10:00", "2027-01-14 11:00")))
    }

    @Test func aboveMidnightIsTheAllDayArea() throws {
        let grid = try GridFixture()
        let top = CalendarGridCursor(at: try grid.slot("2027-01-14", 0))
        let allDay = top.moved(.up, extending: false, dayOnly: false, step: 30, dates: grid.dates)
        #expect(allDay.head.minute == nil)
        #expect(allDay.moved(.down, extending: false, dayOnly: false, step: 30, dates: grid.dates).head.minute == 0)
        #expect(top.moved(.up, extending: true, dayOnly: false, step: 30, dates: grid.dates).head.minute == 0)
    }

    @Test func sidewaysSkipsHiddenWeekends() throws {
        let grid = try GridFixture(showsWeekends: false)
        let friday = CalendarGridCursor(at: try grid.slot("2027-01-15", 600))
        let next = friday.moved(.forward, extending: false, dayOnly: false, step: 30, dates: grid.dates)
        #expect(next.head.day == (try grid.date("2027-01-18")))
    }

    @Test func upAndDownAreWeeksInAMonth() throws {
        let grid = try GridFixture()
        let cursor = CalendarGridCursor(at: try grid.slot("2027-03-24"))
        let down = cursor.moved(.down, extending: false, dayOnly: true, step: 30, dates: grid.dates)
        #expect(down.head == (try grid.slot("2027-03-31")))
    }

    /// The caller may select what it just created; Shift has to go on from there.
    @Test func aRangePicksUpAsACursor() throws {
        let grid = try GridFixture()
        for range in [
            try grid.range("2027-01-14 10:00", "2027-01-14 12:00"),
            try grid.range("2027-01-14", "2027-01-17", allDay: true),
        ] {
            let cursor = CalendarGridCursor(range: range, dayOnly: range.isAllDay, step: 30, calendar: grid.calendar)
            #expect(grid.editor().created(from: cursor.anchor, to: cursor.head) == range)
        }
    }
}

@Suite("Calendar grid: what is under the pointer")
struct CalendarGridSurfaceTests {
    private func surface(_ grid: GridFixture, _ items: [CalendarGridItem], scrollOffset: CGFloat = 0) -> TimeGridSurface
    {
        let days = grid.dates.week(containing: items[0].start)
        return TimeGridSurface(
            days: days, gutter: 50, width: 750, allDayHeight: 40, laneHeight: 20, hourHeight: 40,
            scrollOffset: scrollOffset, placements: grid.placements(items, days),
            allDay: DayRowLayout(
                items: items.filter { !TimeGridLayout.isOnTimeAxis($0) }, days: days, maximumLanes: nil))
    }

    @Test func theAxisFollowsTheScroll() throws {
        let grid = try GridFixture()
        let item = try grid.item("a", "2027-01-14 10:00", "2027-01-14 12:00")
        let surface = surface(grid, [item], scrollOffset: 200)
        // Thursday is the fourth column; 10:00 is 400 points down, 200 of them scrolled away.
        #expect(surface.hit(at: CGPoint(x: 400, y: 40 + 200 + 40)) == .item(item, edge: nil))
        #expect(surface.hit(at: CGPoint(x: 400, y: 40 + 200 + 2)) == .item(item, edge: .start))
        #expect(surface.hit(at: CGPoint(x: 400, y: 40 + 200 + 78)) == .item(item, edge: .end))
        #expect(surface.hit(at: CGPoint(x: 400, y: 40 + 100)) == .slot(try grid.slot("2027-01-14", 450)))
        #expect(surface.hit(at: CGPoint(x: 400, y: 30)) == .slot(try grid.slot("2027-01-14")))
        #expect(surface.hit(at: CGPoint(x: 20, y: 300)) == .nothing)
    }

    @Test func whatContinuesOrIsFixedHasNoEnds() throws {
        let grid = try GridFixture()
        let late = try grid.item("late", "2027-01-14 23:00", "2027-01-15 02:00")
        let next = surface(grid, [late])
        #expect(next.hit(at: CGPoint(x: 500, y: 41)) == .item(late, edge: nil))
        #expect(next.hit(at: CGPoint(x: 500, y: 40 + 79)) == .item(late, edge: .end))
        var fixed = try grid.item("fixed", "2027-01-14 10:00", "2027-01-14 12:00")
        fixed.canMove = false
        #expect(surface(grid, [fixed]).hit(at: CGPoint(x: 400, y: 441)) == .item(fixed, edge: nil))
    }

    @Test func barsHaveSides() throws {
        let grid = try GridFixture()
        let bar = try grid.item("bar", "2027-01-12", "2027-01-14", allDay: true)
        let surface = surface(grid, [bar])
        #expect(surface.hit(at: CGPoint(x: 152, y: 10)) == .item(bar, edge: .start))
        #expect(surface.hit(at: CGPoint(x: 250, y: 10)) == .item(bar, edge: nil))
        #expect(surface.hit(at: CGPoint(x: 348, y: 10)) == .item(bar, edge: .end))
        #expect(surface.hit(at: CGPoint(x: 352, y: 10)) == .slot(try grid.slot("2027-01-14")))
    }

    @Test func aDragThatLeavesTheGridStaysOnItsNearestDay() throws {
        let grid = try GridFixture()
        let surface = surface(grid, [try grid.item("a", "2027-01-14 10:00", "2027-01-14 12:00")])
        #expect(surface.nearestSlot(to: CGPoint(x: -100, y: 5_000)) == (try grid.slot("2027-01-11", 1_440)))
        #expect(surface.nearestSlot(to: CGPoint(x: 5_000, y: -5)) == (try grid.slot("2027-01-17")))
    }

    @Test func aYearAnswersPerDayAndNotBetweenMonths() throws {
        let grid = try GridFixture()
        let layout = YearLayout(
            months: grid.dates.months(inYearOf: try grid.date("2027-01-01")), dates: grid.dates, width: 1_000,
            available: 800, spacing: 20, showsWeekNumbers: false)
        for month in layout.surface.months {
            let index = try #require(month.days.firstIndex { $0 != nil })
            let day = try #require(month.days[index])
            #expect(day.start == month.start)
            let point = CGPoint(
                x: month.frame.minX + (CGFloat(index) + 0.5) * month.frame.width / 7, y: month.frame.minY + 2)
            #expect(layout.surface.hit(at: point) == .slot(CalendarGridSlot(day: day.start, minute: nil)))
            #expect(
                month.days.compactMap(\.self).count
                    == grid.calendar.range(of: .day, in: .month, for: month.start)?.count)
        }
        #expect(layout.surface.hit(at: CGPoint(x: 5, y: 5)) == .nothing)
    }
}

@Suite("Calendar grid: labels and styles")
struct CalendarGridLabelsTests {
    @Test func anEventIsReadWithTitleTimeAndEveryStyle() throws {
        let grid = try GridFixture()
        let labels = CalendarGridLabels(calendar: grid.calendar, locale: Locale(identifier: "en_GB"))
        var item = try grid.item("Menu tasting", "2027-01-14 10:00", "2027-01-14 11:00")
        item.answer = .needsAction
        item.isTentative = true
        item.hasAttendees = true
        item.location = "Kitchen"
        item.calendarName = "Work"
        #expect(
            labels.spoken(item)
                == "Menu tasting, Thursday, 14 January 2027, 10:00 to 11:00, Invitation, not answered, Tentative, "
                + "With attendees, Kitchen, Work")
    }

    @Test func anAllDayEventIsReadToItsLastDay() throws {
        let grid = try GridFixture()
        let labels = CalendarGridLabels(calendar: grid.calendar, locale: Locale(identifier: "en_GB"))
        #expect(
            labels.spoken(try grid.range("2027-01-14", "2027-01-16", allDay: true))
                == "All day, Thursday, 14 January 2027 to Friday, 15 January 2027")
        #expect(
            labels.spoken(try grid.range("2027-01-14", "2027-01-15", allDay: true))
                == "All day, Thursday, 14 January 2027")
    }

    @Test func theHoursFollowTheLocale() throws {
        let grid = try GridFixture()
        let date = try grid.date("2027-01-14 15:00")
        #expect(CalendarGridLabels(calendar: grid.calendar, locale: Locale(identifier: "de_DE")).hour(date) == "15:00")
        let american = CalendarGridLabels(calendar: grid.calendar, locale: Locale(identifier: "en_US")).hour(date)
        #expect(american.replacing("\u{202F}", with: " ") == "3 PM")
    }

    /// Whatever colour a calendar has, Increase Contrast shows it.
    @Test func everyColourIsLegibleWithIncreasedContrast() {
        for color in [
            NCRGB.white, .black, NCRGB(red8: 255, green8: 240, blue8: 120), NCRGB(red8: 20, green8: 20, blue8: 60),
        ] {
            #expect(NCContrast.meets(NCContrast.aaNonText, CalendarEventInk.legible(color, onDark: false), .white))
            #expect(NCContrast.meets(NCContrast.aaNonText, CalendarEventInk.legible(color, onDark: true), .black))
        }
    }
}
