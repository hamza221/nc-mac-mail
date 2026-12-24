// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing

@testable import NCMailCore

/// Dragging: another time for one date, for the later ones, or for the whole series.
@Suite("Moving an event")
struct ICalMovingTests {
    private static let now = Date(timeIntervalSince1970: 1_798_000_000)
    private static let berlin: TimeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt

    private static func object(_ name: String = "VEVENT", _ parts: [String]...) throws -> ICalendar {
        let body = parts.flatMap { ["BEGIN:" + name, "UID:u"] + $0 + ["END:" + name] }
        return try ICalendar.parse(
            (["BEGIN:VCALENDAR", "VERSION:2.0"] + body + ["END:VCALENDAR"]).joined(separator: "\r\n"))
    }

    /// The object after dragging the occurrence at `id` to `start`, read on a clock in Berlin.
    private static func move(
        _ calendar: ICalendar, _ id: String?, to start: String, until end: String? = nil, _ scope: ICalScope
    ) throws -> ICalEdit {
        let id = id.map(ICalRecurrenceID.init(rawValue:))
        let component = try #require(calendar.component(at: id))
        let edited = calendar.retimed(
            component, start: try Moment.date(start), end: try end.map(Moment.date), isAllDay: false,
            displayZone: berlin)
        return try calendar.moving(id, to: edited, scope: scope, newUID: "new", timestamp: now)
    }

    private static func updated(_ edit: ICalEdit) throws -> ICalendar {
        guard case .updated(let calendar) = edit else { throw Unexpected() }
        return calendar
    }

    private struct Unexpected: Error {}

    private static func lines(_ calendar: ICalendar, _ names: String..., at index: Int = 0) -> [String] {
        let component = calendar.root.components[index]
        return names.flatMap { component.properties($0).map(\.serializedLine) }
    }

    private static func starts(_ calendar: ICalendar, _ from: String, _ to: String) throws -> [String] {
        calendar.occurrences(in: try Moment.date(from)..<Moment.date(to), displayZone: berlin).occurrences
            .map { Moment.text($0.start) }
    }

    // MARK: - Writing a time

    @Test("a time stays in its own zone, and a duration stays a duration")
    func keepsItsForm() throws {
        let zoned = try Self.object(
            "VEVENT",
            ["DTSTART;TZID=America/New_York:20270114T040000", "DTEND;TZID=Europe/Berlin:20270114T110000"])
        // A flight: each end on its own clock.
        #expect(
            Self.lines(
                try Self.updated(try Self.move(zoned, nil, to: "20270114T100000Z", .occurrence)), "DTSTART", "DTEND")
                == ["DTSTART;TZID=America/New_York:20270114T050000", "DTEND;TZID=Europe/Berlin:20270114T120000"])

        let long = try Self.object("VEVENT", ["DTSTART:20270114T090000Z", "DURATION:PT45M"])
        #expect(
            Self.lines(
                try Self.updated(try Self.move(long, nil, to: "20270115T090000Z", .occurrence)), "DTSTART",
                "DURATION", "DTEND") == ["DTSTART:20270115T090000Z", "DURATION:PT45M"])
        #expect(
            Self.lines(
                try Self.updated(
                    try Self.move(long, nil, to: "20270114T090000Z", until: "20270114T100000Z", .occurrence)),
                "DTSTART", "DURATION", "DTEND") == ["DTSTART:20270114T090000Z", "DTEND:20270114T100000Z"])

        let floating = try Self.object("VEVENT", ["DTSTART:20270114T073000", "DTEND:20270114T080000"])
        #expect(
            Self.lines(
                try Self.updated(try Self.move(floating, nil, to: "20270114T080000Z", .occurrence)), "DTSTART",
                "DTEND") == ["DTSTART:20270114T090000", "DTEND:20270114T093000"])
    }

    @Test("a zone only the object knows is written in that zone")
    func customZone() throws {
        let text = [
            "BEGIN:VCALENDAR", "VERSION:2.0", "BEGIN:VTIMEZONE", "TZID:Inn", "BEGIN:STANDARD",
            "DTSTART:19700101T000000", "TZOFFSETFROM:+0200", "TZOFFSETTO:+0200", "END:STANDARD", "END:VTIMEZONE",
            "BEGIN:VEVENT", "UID:u", "DTSTART;TZID=Inn:20270114T100000", "DTEND;TZID=Inn:20270114T110000",
            "END:VEVENT", "END:VCALENDAR",
        ]
        let calendar = try ICalendar.parse(text.joined(separator: "\r\n"))
        let moved = try Self.updated(try Self.move(calendar, nil, to: "20270114T100000Z", .occurrence))
        #expect(
            Self.lines(moved, "DTSTART", "DTEND", at: 1)
                == ["DTSTART;TZID=Inn:20270114T120000", "DTEND;TZID=Inn:20270114T130000"])
    }

    @Test("days and times change into each other")
    func allDay() throws {
        let timed = try Self.object("VEVENT", ["DTSTART:20270114T090000Z", "DURATION:PT1H", "SUMMARY:Fair"])
        // Midnight in Berlin.
        let day = timed.retimed(
            try #require(timed.component(at: nil)), start: try Moment.date("20270115T230000Z"),
            end: try Moment.date("20270116T230000Z"), isAllDay: true, displayZone: Self.berlin)
        #expect(
            day.properties.map(\.serializedLine)
                == ["UID:u", "DTSTART;VALUE=DATE:20270116", "SUMMARY:Fair"])

        let fair = try Self.object("VEVENT", ["DTSTART;VALUE=DATE:20270114", "DTEND;VALUE=DATE:20270116"])
        let component = try #require(fair.component(at: nil))
        func change(_ start: String, _ end: String?, _ isAllDay: Bool) throws -> [String] {
            fair.retimed(
                component, start: try Moment.date(start), end: try end.map(Moment.date), isAllDay: isAllDay,
                displayZone: Self.berlin
            ).properties.dropFirst().map(\.serializedLine)
        }
        #expect(
            try change("20270119T230000Z", nil, true) == ["DTSTART;VALUE=DATE:20270120", "DTEND;VALUE=DATE:20270122"])
        #expect(
            try change("20270113T230000Z", "20270116T230000Z", true)
                == ["DTSTART;VALUE=DATE:20270114", "DTEND;VALUE=DATE:20270117"])
        #expect(
            try change("20270114T090000Z", "20270114T100000Z", false)
                == ["DTSTART:20270114T090000Z", "DTEND:20270114T100000Z"])
    }

    @Test("a task keeps the times it has, and gets a due time when it has none")
    func tasks() throws {
        func times(_ lines: [String], _ start: String, _ end: String?, allDay: Bool = false) throws -> [String] {
            let calendar = try Self.object("VTODO", lines)
            return calendar.retimed(
                try #require(calendar.component(at: nil)), start: try Moment.date(start),
                end: try end.map(Moment.date), isAllDay: allDay, displayZone: Self.berlin
            ).properties.dropFirst().map(\.serializedLine)
        }
        #expect(try times([], "20270114T090000Z", nil) == ["DUE:20270114T090000Z"])
        #expect(try times([], "20270113T230000Z", nil, allDay: true) == ["DUE;VALUE=DATE:20270114"])
        #expect(try times(["DUE:20270114T090000Z"], "20270115T090000Z", nil) == ["DUE:20270115T090000Z"])
        #expect(try times(["DTSTART:20270114T090000Z"], "20270115T090000Z", nil) == ["DTSTART:20270115T090000Z"])
        // Pulled longer, it is planned from then to then.
        #expect(
            try times(["DUE:20270114T090000Z"], "20270114T090000Z", "20270114T100000Z")
                == ["DTSTART:20270114T090000Z", "DUE:20270114T100000Z"])
        // Due on its last day, not on the day after.
        #expect(
            try times(
                ["DTSTART;VALUE=DATE:20270114", "DUE;VALUE=DATE:20270115"], "20270115T230000Z", nil, allDay: true)
                == ["DTSTART;VALUE=DATE:20270116", "DUE;VALUE=DATE:20270117"])
        #expect(
            try times(["DUE;VALUE=DATE:20270114"], "20270114T090000Z", "20270114T100000Z") == ["DUE:20270114T090000Z"])
    }

    // MARK: - Moving a series

    private static let monday = [
        "DTSTART;TZID=Europe/Berlin:20270104T100000", "DTEND;TZID=Europe/Berlin:20270104T110000",
    ]

    @Test("all events, from a later date: every date moves as far, and the rule with them")
    func series() throws {
        let calendar = try Self.object(
            "VEVENT",
            Self.monday + [
                "RRULE:FREQ=WEEKLY;UNTIL=20270201T090000Z;BYDAY=MO", "EXDATE;TZID=Europe/Berlin:20270118T100000",
                "ORGANIZER:mailto:a@example.invalid", "ATTENDEE;PARTSTAT=ACCEPTED:mailto:b@example.invalid",
                "SEQUENCE:3",
            ],
            [
                "RECURRENCE-ID;TZID=Europe/Berlin:20270125T100000", "DTSTART;TZID=Europe/Berlin:20270125T150000",
                "DTEND;TZID=Europe/Berlin:20270125T160000",
            ])
        // The second Monday to Tuesday, an hour later.
        let moved = try Self.updated(try Self.move(calendar, "20270111T090000Z", to: "20270112T100000Z", .series))
        #expect(
            Self.lines(moved, "DTSTART", "DTEND", "RRULE", "EXDATE", "ATTENDEE", "SEQUENCE") == [
                "DTSTART;TZID=Europe/Berlin:20270105T110000", "DTEND;TZID=Europe/Berlin:20270105T120000",
                "RRULE:FREQ=WEEKLY;UNTIL=20270202T100000Z;BYDAY=TU", "EXDATE;TZID=Europe/Berlin:20270119T110000",
                "ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:b@example.invalid", "SEQUENCE:4",
            ])
        // What was changed on its own keeps its time and goes on standing for its date.
        #expect(Self.lines(moved, "RECURRENCE-ID", at: 1) == ["RECURRENCE-ID;TZID=Europe/Berlin:20270126T110000"])
        #expect(
            try Self.starts(moved, "20270101T000000Z", "20270301T000000Z") == [
                "20270105T100000Z", "20270112T100000Z", "20270125T140000Z", "20270202T100000Z",
            ])
    }

    @Test("this and future: the old series ends before, the new one is on the new day")
    func future() throws {
        let calendar = try Self.object("VEVENT", Self.monday + ["RRULE:FREQ=WEEKLY;COUNT=4;BYDAY=MO"])
        guard
            case .split(let original, let future) = try Self.move(
                calendar, "20270118T090000Z", to: "20270120T090000Z", .future)
        else {
            Issue.record("not split")
            return
        }
        #expect(
            try Self.starts(original, "20270101T000000Z", "20270301T000000Z") == [
                "20270104T090000Z", "20270111T090000Z",
            ])
        #expect(Self.lines(future, "RRULE") == ["RRULE:FREQ=WEEKLY;COUNT=2;BYDAY=WE"])
        #expect(
            try Self.starts(future, "20270101T000000Z", "20270301T000000Z") == [
                "20270120T090000Z", "20270127T090000Z",
            ])
    }

    @Test("a new length for all events leaves every start alone")
    func length() throws {
        let calendar = try Self.object("VEVENT", Self.monday + ["RRULE:FREQ=WEEKLY;BYDAY=MO"])
        let moved = try Self.updated(
            try Self.move(
                calendar, "20270111T090000Z", to: "20270111T090000Z", until: "20270111T113000Z", .series))
        #expect(
            Self.lines(moved, "DTSTART", "DTEND", "RRULE") == [
                "DTSTART;TZID=Europe/Berlin:20270104T100000", "DTEND;TZID=Europe/Berlin:20270104T123000",
                "RRULE:FREQ=WEEKLY;BYDAY=MO",
            ])
    }

    @Test("one occurrence becomes an exception, and the series is left as it was")
    func occurrence() throws {
        let calendar = try Self.object("VEVENT", Self.monday + ["RRULE:FREQ=WEEKLY;BYDAY=MO"])
        let moved = try Self.updated(
            try Self.move(calendar, "20270111T090000Z", to: "20270112T100000Z", .occurrence))
        #expect(moved.root.components.first == calendar.root.components.first)
        #expect(
            Self.lines(moved, "RECURRENCE-ID", "DTSTART", at: 1) == [
                "RECURRENCE-ID;TZID=Europe/Berlin:20270111T100000", "DTSTART;TZID=Europe/Berlin:20270112T110000",
            ])
    }

    /// Dates are wall clock seconds: a Monday the 4th, moved by `days`.
    @Test(
        "rules follow, or say that they cannot",
        arguments: [
            ("FREQ=DAILY", 1, "FREQ=DAILY"),
            ("FREQ=DAILY;BYDAY=MO,TU,WE,TH,FR", 1, nil),
            ("FREQ=WEEKLY;BYDAY=MO,WE,FR", 1, "FREQ=WEEKLY;BYDAY=TU,TH,SA"),
            ("FREQ=WEEKLY;BYDAY=MO,WE", -1, "FREQ=WEEKLY;BYDAY=SU,TU"),
            // Weeks of two days: where a week begins decides which belong together.
            ("FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,SU", 1, "FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,MO;WKST=TU"),
            ("FREQ=MONTHLY", 3, "FREQ=MONTHLY"),
            ("FREQ=MONTHLY;BYMONTHDAY=4", 3, "FREQ=MONTHLY;BYMONTHDAY=7"),
            ("FREQ=MONTHLY;BYMONTHDAY=4,20", 3, "FREQ=MONTHLY;BYMONTHDAY=7,23"),
            ("FREQ=MONTHLY;BYMONTHDAY=4,28", 3, nil),
            ("FREQ=MONTHLY;BYDAY=1MO", 1, "FREQ=MONTHLY;BYDAY=1TU"),
            ("FREQ=MONTHLY;BYDAY=1MO", 7, "FREQ=MONTHLY;BYDAY=2MO"),
            ("FREQ=MONTHLY;BYDAY=1MO", 25, "FREQ=MONTHLY;BYDAY=-1FR"),
            ("FREQ=MONTHLY;BYDAY=MO", 1, nil),
            ("FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=1", 1, nil),
            ("FREQ=YEARLY;BYMONTH=1;BYMONTHDAY=4", 30, "FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=3"),
            ("FREQ=YEARLY;BYMONTH=1;BYDAY=1MO", 1, "FREQ=YEARLY;BYMONTH=1;BYDAY=1TU"),
            ("FREQ=YEARLY;BYMONTH=1,6", 1, nil),
            ("FREQ=YEARLY;BYWEEKNO=1;BYDAY=MO", 1, nil),
        ] as [(String, Int, String?)])
    func rules(raw: String, days: Int, expected: String?) throws {
        let rule = try #require(ICalRecurrenceRule(raw))
        let start = CivilTime.day(year: 2027, month: 1, day: 4) * 86_400 + 36_000
        #expect(rule.following(from: start, to: start + days * 86_400, hasExceptions: false)?.rawValue == expected)
        // Only another hour: any rule that names no hour can follow.
        #expect(rule.following(from: start, to: start + 3_600, hasExceptions: true)?.rawValue == raw)
    }

    @Test("a day of the month does not follow over an exception it would lose")
    func ruleWithExceptions() throws {
        let start = CivilTime.day(year: 2027, month: 1, day: 4) * 86_400
        func follows(_ raw: String, _ days: Int) throws -> Bool {
            try #require(ICalRecurrenceRule(raw))
                .following(from: start, to: start + days * 86_400, hasExceptions: true) != nil
        }
        #expect(try follows("FREQ=MONTHLY;BYMONTHDAY=4", 5))
        #expect(try !follows("FREQ=MONTHLY;BYMONTHDAY=4", 26))
        #expect(try !follows("FREQ=MONTHLY;BYDAY=1MO", 1))
        #expect(try follows("FREQ=WEEKLY;BYDAY=MO", 1))
        #expect(
            try #require(ICalRecurrenceRule("FREQ=DAILY;BYHOUR=9")).following(
                from: start, to: start + 3_600, hasExceptions: false) == nil)
    }

    @Test("what cannot follow is not offered, and is refused")
    func scopes() throws {
        func offered(_ lines: [String], _ id: String, to start: String) throws -> [ICalScope] {
            let calendar = try Self.object("VEVENT", Self.monday + lines)
            let id = ICalRecurrenceID(rawValue: id)
            let edited = calendar.retimed(
                try #require(calendar.component(at: id)), start: try Moment.date(start), isAllDay: false,
                displayZone: Self.berlin)
            return calendar.scopes(forMoving: id, to: edited)
        }
        let weekly = ["RRULE:FREQ=WEEKLY;BYDAY=MO"]
        #expect(
            try offered(weekly, "20270111T090000Z", to: "20270112T090000Z") == [.occurrence, .future, .series])
        #expect(try offered(weekly, "20270104T090000Z", to: "20270105T090000Z") == [.series])
        #expect(try offered([], "20270104T090000Z", to: "20270105T090000Z") == [.occurrence])
        let workday = ["RRULE:FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=2"]
        let listed = ["RDATE;TZID=Europe/Berlin:20270111T100000"]
        #expect(try offered(listed, "20270111T090000Z", to: "20270112T090000Z") == [.occurrence])
        #expect(try offered(listed, "20270104T090000Z", to: "20270105T090000Z").isEmpty)
        #expect(try offered(["RRULE:FREQ=DAILY;RSCALE=X"], "20270104T090000Z", to: "20270105T090000Z").isEmpty)

        let calendar = try Self.object("VEVENT", Self.monday + workday)
        #expect(throws: ICalEditError.scopeNotOffered) {
            try Self.move(calendar, "20270202T090000Z", to: "20270203T090000Z", .series)
        }
        // Another hour is fine for every date.
        #expect(try offered(workday, "20270202T090000Z", to: "20270202T100000Z").count == 3)
    }
}
