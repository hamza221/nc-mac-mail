// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailFixtures
import Testing

@testable import NCMailCore

/// What the server cannot be asked: tasks, display zones, bounds, and rules it refuses.
@Suite("Recurrence rules, times and bounds")
struct ICalRecurrenceTests {
    private static func object(_ name: String = "VEVENT", _ lines: String...) throws -> ICalendar {
        let body =
            ["BEGIN:VCALENDAR", "VERSION:2.0", "BEGIN:" + name, "UID:u"] + lines + ["END:" + name, "END:VCALENDAR"]
        return try ICalendar.parse(body.joined(separator: "\r\n"))
    }

    private static func starts(
        _ calendar: ICalendar, _ from: String, _ to: String, zone: TimeZone = .gmt
    ) throws -> [String] {
        let range = try Moment.date(from)..<Moment.date(to)
        return calendar.occurrences(in: range, displayZone: zone).occurrences.map { Moment.text($0.start) }
    }

    // MARK: - Rule text

    @Test(arguments: [
        "FREQ=DAILY", "FREQ=WEEKLY;INTERVAL=2;UNTIL=20270109T010000Z;BYDAY=TU,SU;WKST=SU",
        "FREQ=MONTHLY;COUNT=3;BYDAY=2TU,-1FR", "FREQ=YEARLY;BYMONTH=3,9;BYMONTHDAY=1,-1",
        "FREQ=YEARLY;BYWEEKNO=1,-1;BYDAY=MO",
        "FREQ=YEARLY;BYYEARDAY=1,-1;BYHOUR=0,23;BYMINUTE=0;BYSECOND=59;BYSETPOS=-1",
        "FREQ=SECONDLY", "FREQ=MINUTELY;INTERVAL=5", "FREQ=HOURLY",
    ])
    func writesWhatItRead(_ raw: String) throws {
        let rule = try #require(ICalRecurrenceRule(raw))
        #expect(rule.rawValue == raw)
        #expect(ICalRecurrence(raw).rawValue == raw)
    }

    @Test(arguments: [
        "", "INTERVAL=2", "FREQ=FORTNIGHTLY", "FREQ=DAILY;INTERVAL=0", "FREQ=DAILY;COUNT=0", "FREQ=DAILY;FREQ=WEEKLY",
        "FREQ=DAILY;X-NAME=1", "FREQ=DAILY;UNTIL=soon", "FREQ=MONTHLY;BYDAY=XX", "FREQ=MONTHLY;BYDAY=MO,",
        "FREQ=MONTHLY;BYMONTHDAY=0",
        "FREQ=MONTHLY;BYMONTHDAY=32", "FREQ=DAILY;BYHOUR=24", "FREQ=MONTHLY;BYWEEKNO=3", "FREQ=WEEKLY;BYMONTHDAY=1",
        "FREQ=DAILY;BYYEARDAY=5", "FREQ=MONTHLY;BYSETPOS=1", "FREQ=YEARLY;BYWEEKNO=3;BYDAY=1MO",
        "FREQ=DAILY;INTERVAL=99999999999999999999",
    ])
    func keepsWhatItCannotRead(_ raw: String) {
        #expect(ICalRecurrence(raw) == .unsupported(raw))
    }

    // MARK: - Shapes the server refuses or drops

    @Test func shortRulesFilterAndPickPositions() throws {
        let minutely = try Self.object(
            "VEVENT", "DTSTART:20270104T080000Z", "RRULE:FREQ=MINUTELY;INTERVAL=20;BYHOUR=8,23;BYDAY=MO")
        #expect(
            try Self.starts(minutely, "20270104T000000Z", "20270111T081500Z") == [
                "20270104T080000Z", "20270104T082000Z", "20270104T084000Z",
                "20270104T230000Z", "20270104T232000Z", "20270104T234000Z", "20270111T080000Z",
            ])
        let secondly = try Self.object(
            "VEVENT", "DTSTART:20270104T080000Z", "RRULE:FREQ=SECONDLY;BYMONTH=2;BYHOUR=3;BYMINUTE=4;BYSECOND=5,6")
        #expect(
            try Self.starts(secondly, "20270201T000000Z", "20270203T000000Z") == [
                "20270201T030405Z", "20270201T030406Z", "20270202T030405Z", "20270202T030406Z",
            ])
        let hourly = try Self.object(
            "VEVENT", "DTSTART:20270104T080000Z", "RRULE:FREQ=HOURLY;BYMINUTE=0,20,40;BYSETPOS=1,-1;COUNT=4")
        #expect(
            try Self.starts(hourly, "20270104T000000Z", "20270105T000000Z") == [
                "20270104T080000Z", "20270104T084000Z", "20270104T090000Z", "20270104T094000Z",
            ])
        let positions = try Self.object(
            "VEVENT", "DTSTART:20270104T090000Z", "RRULE:FREQ=DAILY;BYHOUR=9,12,18;BYSETPOS=-1;COUNT=3")
        #expect(
            try Self.starts(positions, "20270104T000000Z", "20270110T000000Z") == [
                "20270104T090000Z", "20270104T180000Z", "20270105T180000Z",
            ])
    }

    /// A rule from the last century must be entered near the range, in the right phase.
    @Test(
        arguments: [
            ("FREQ=DAILY;INTERVAL=3", 3), ("FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SU;WKST=SU", nil),
            ("FREQ=MONTHLY;INTERVAL=5;BYDAY=-1FR", nil),
            ("FREQ=YEARLY;INTERVAL=3;BYMONTH=2;BYMONTHDAY=-1", nil), ("FREQ=YEARLY;BYWEEKNO=53;BYDAY=MO,SU", nil),
            ("FREQ=HOURLY;INTERVAL=7", nil), ("FREQ=MINUTELY;INTERVAL=1441", nil),
        ] as [(String, Int?)])
    func jumpingAheadChangesNothing(_ raw: String, _ stepInDays: Int?) throws {
        let zone = ICalZone.system(try #require(TimeZone(identifier: "Europe/Berlin")))
        let rule = try #require(ICalRecurrenceRule(raw))
        let start = CivilTime.seconds(try Moment.date("19981228T073000Z"))
        let near = CivilTime.seconds(try Moment.date("20320201T000000Z"))
        var walked = ICalRuleIterator(rule: rule, start: start, zone: zone, until: nil, budget: 10_000_000)
        var jumped = walked
        jumped.skip(to: near)
        var expected = walked.next()
        while let stamp = expected, stamp < near { expected = walked.next() }
        var actual = jumped.next()
        while let stamp = actual, stamp < near { actual = jumped.next() }
        for _ in 0..<20 {
            let stamp = try #require(expected)
            #expect(actual == stamp)
            if let stepInDays { #expect((stamp - start + 7_200) / 86_400 % stepInDays == 0) }
            expected = walked.next()
            actual = jumped.next()
        }
    }

    @Test func aRuleThatNeverMatchesReturns() throws {
        let never = try Self.object("VEVENT", "DTSTART:20270104T080000Z", "RRULE:FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=30")
        let forever = Date.distantPast..<Date.distantFuture
        #expect(never.occurrences(in: forever, displayZone: .gmt).occurrences.count == 1)
        #expect(never.bounds()?.lastEnd == nil)
        let filtered = try Self.object(
            "VEVENT", "DTSTART:20270104T080000Z", "RRULE:FREQ=SECONDLY;INTERVAL=60;BYSECOND=30")
        let expansion = filtered.occurrences(in: forever, displayZone: .gmt)
        #expect(expansion.occurrences.count == 1)
        #expect(expansion.isTruncated)
    }

    // MARK: - Times

    @Test func floatingAndAllDayFollowTheDisplayZone() throws {
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let floating = try Self.object("VEVENT", "DTSTART:20270104T073000", "RRULE:FREQ=DAILY;COUNT=2")
        #expect(
            try Self.starts(floating, "20270101T000000Z", "20270110T000000Z", zone: tokyo) == [
                "20270103T223000Z", "20270104T223000Z",
            ])
        let allDay = try Self.object("VEVENT", "DTSTART;VALUE=DATE:20270104")
        let range = try Moment.date("20270104T000000Z")..<Moment.date("20270104T010000Z")
        let occurrence = try #require(allDay.occurrences(in: range, displayZone: tokyo).occurrences.first)
        #expect(occurrence.isAllDay)
        #expect(Moment.text(occurrence.start) == "20270103T150000Z")
        #expect(Moment.text(occurrence.end) == "20270104T150000Z")
        #expect(occurrence.recurrenceID.rawValue == "20270104")
        // The day is over in Tokyo by the afternoon in Greenwich.
        #expect(try Self.starts(allDay, "20270104T160000Z", "20270105T000000Z", zone: tokyo).isEmpty)
    }

    @Test func resolvesATimeThroughTheObjectsOwnZone() throws {
        let calendar = try ICalendar.parse(try FixtureBytes.data("ical-series-rfc-custom-zone.ics"))
        let start = try #require(calendar.events.first?.start)
        #expect(start.date == nil)
        #expect(calendar.date(of: start, displayZone: .gmt).map(Moment.text) == "20270326T063000Z")
        // Nobody defines this zone, so the clock reading is all there is.
        let unknown = ICalDateTime(raw: "20270104T100000", timeZoneID: "Nowhere/Known")
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        #expect(calendar.date(of: unknown, displayZone: berlin).map(Moment.text) == "20270104T090000Z")
    }

    @Test func writesTimesInEveryShape() throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let date = try Moment.date("20270103T233000Z")
        #expect(ICalDateTime.utc(date).property("DTSTART").serializedLine == "DTSTART:20270103T233000Z")
        #expect(
            ICalDateTime.zoned(date, in: berlin).property("DTSTART").serializedLine
                == "DTSTART;TZID=Europe/Berlin:20270104T003000")
        #expect(ICalDateTime.floating(date, in: berlin).property("DTSTART").serializedLine == "DTSTART:20270104T003000")
        #expect(
            ICalDateTime.allDay(date, in: berlin).property("DTSTART").serializedLine == "DTSTART;VALUE=DATE:20270104")
    }

    // MARK: - Tasks

    @Test func tasksHappenAtTheirDates() throws {
        let dueOnly = try Self.object("VTODO", "DUE;VALUE=DATE:20270110")
        let day = try #require(
            dueOnly.occurrences(
                in: try Moment.date("20270110T000000Z")..<Moment.date("20270111T000000Z"), displayZone: .gmt
            ).occurrences.first)
        #expect(Moment.text(day.end) == "20270111T000000Z")
        let repeating = try Self.object(
            "VTODO", "DTSTART:20270104T080000Z", "DUE:20270104T100000Z", "RRULE:FREQ=WEEKLY;COUNT=2")
        #expect(
            try Self.starts(repeating, "20270101T000000Z", "20270201T000000Z") == [
                "20270104T080000Z", "20270111T080000Z",
            ])
        let undated = try Self.object("VTODO", "SUMMARY:Some day")
        #expect(undated.occurrences(in: .distantPast ..< .distantFuture, displayZone: .gmt).occurrences.isEmpty)
        #expect(undated.bounds() == nil)
        #expect(undated.component(at: nil)?.property("SUMMARY")?.rawValue == "Some day")
    }

    // MARK: - Bounds

    @Test(
        arguments: [
            ("dst-spring", "20270322T083000Z", nil),
            ("count-with-exceptions", "20270104T070000Z", "20270208T080000Z"),
            ("first-excluded", "20270111T070000Z", "20270118T080000Z"),
            ("until-other-zone", "20270105T010000Z", "20270109T020000Z"),
            ("dates-only", "20270104T070000Z", "20270705T090000Z"),
            ("all-day-weekly", "20270301T000000Z", "20270421T000000Z"),
            ("override-without-series", "20270113T100000Z", "20270210T140000Z"),
            ("rfc-unsupported-rule", "20270131T070000Z", "20270131T080000Z"),
            ("rfc-this-and-future", "20270104T090000Z", "20270209T150000Z"),
        ] as [(String, String, String?)])
    func boundsCoverEveryOccurrence(_ name: String, _ first: String, _ last: String?) throws {
        let calendar = try ICalendar.parse(try FixtureBytes.data("ical-series-\(name).ics"))
        let bounds = try #require(calendar.bounds())
        #expect(Moment.text(bounds.firstStart) == first)
        #expect(bounds.lastEnd.map(Moment.text) == last)
    }

    @Test func aSingleEventHasAnEndEvenWhenItNamesNone() throws {
        let timed = try #require(try Self.object("VEVENT", "DTSTART:20270104T080000Z").bounds())
        #expect(timed.lastEnd == timed.firstStart)
        let day = try #require(try Self.object("VEVENT", "DTSTART;VALUE=DATE:20270104").bounds())
        #expect(day.lastEnd.map(Moment.text) == "20270105T000000Z")
    }

    /// The numbers WS-47 plans with: one endless weekly series, one month.
    @Test func expandingAMonthOfAnOldEndlessSeriesIsCheap() throws {
        let calendar = try ICalendar.parse(try FixtureBytes.data("event-standup.ics"))
        let range = try Moment.date("20360901T000000Z")..<Moment.date("20361001T000000Z")
        #expect(calendar.occurrences(in: range, displayZone: .gmt).occurrences.count == 22)
        let elapsed = ContinuousClock().measure {
            for _ in 0..<500 { _ = calendar.occurrences(in: range, displayZone: .gmt) }
        }
        // Measured numbers are in ADR-0170; the bound only catches a walk from 2026.
        #expect(elapsed < .seconds(5), "500 series took \(elapsed)")
    }
}
