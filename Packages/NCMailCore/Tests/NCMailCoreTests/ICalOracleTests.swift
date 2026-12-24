// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailFixtures
import Testing

@testable import NCMailCore

/// Our expansion against the server's `<c:expand>` of the same object, both recorded by
/// `Scripts/record-recurrence-fixtures.sh` (ADR-0143).
@Suite("Recurrence against the server")
struct ICalOracleTests {
    struct Series: Decodable, CustomTestStringConvertible {
        var name: String
        var start: String
        var end: String
        var step: String
        var status: Int

        var testDescription: String { name }

        func calendar() throws -> ICalendar {
            try ICalendar.parse(try FixtureBytes.data("ical-series-\(name).ics"))
        }

        func range() throws -> Range<Date> { try Moment.date(start)..<Moment.date(end) }

        /// Starts, ends and slots the server gives, in UTC. It reads floating times as UTC, so
        /// our display zone is UTC in these tests.
        func serverAnswer() throws -> [String] {
            let answer = try ICalendar.parse(try FixtureBytes.data("ical-series-\(name).expanded.ics"))
            return answer.events.map { event in
                let slot = event.component.property("RECURRENCE-ID")?.rawValue ?? ""
                return "\(event.start?.raw ?? "")/\(event.end?.raw ?? "") \(slot)"
            }
            .sorted()
        }
    }

    static func recorded() throws -> [Series] {
        try JSONDecoder().decode([Series].self, from: FixtureBytes.data("ical-series-manifest.json"))
    }

    static func describe(_ occurrence: ICalOccurrence) -> String {
        func text(_ date: Date) -> String {
            occurrence.isAllDay ? String(Moment.text(date).prefix(8)) : Moment.text(date)
        }
        // The server leaves DTEND out where the object has none.
        let end = occurrence.component.property("DTEND") == nil ? "" : text(occurrence.end)
        // Our id says when a time is floating; the server's answer is always in UTC.
        let slot = occurrence.recurrenceID.rawValue
        return "\(text(occurrence.start))/\(end) \(slot.contains("T") && !slot.hasSuffix("Z") ? slot + "Z" : slot)"
    }

    @Test(
        "starts, ends and recurrence ids equal the server's",
        arguments: try recorded().filter { !$0.name.hasPrefix("rfc-") })
    func equalsTheServer(_ series: Series) throws {
        #expect(series.status == 207)
        let ours = try series.calendar().occurrences(in: series.range(), displayZone: .gmt)
        let (expected, actual) = (try series.serverAnswer(), ours.occurrences.map(Self.describe).sorted())
        if series.name == "override-without-series" {
            // The server takes the first override for the series and renames its slot after its new
            // time. We keep the slot the organiser knows; the times agree.
            #expect(actual.map { $0.prefix { $0 != " " } } == expected.map { $0.prefix { $0 != " " } })
        } else {
            #expect(actual == expected)
        }
        #expect(!ours.isTruncated)
        #expect(ours.unsupportedRule == nil)
    }

    @Test func theSetCoversWhatTheBriefAsksFor() throws {
        let names = Set(try Self.recorded().map(\.name))
        let required: Set = [
            "dst-spring", "dst-spring-gap", "dst-autumn", "dst-autumn-repeated-hour", "leap-day-yearly",
            "monthly-last-workday",
            "override-moved-outside", "until-other-zone", "all-day-weekly",
        ]
        #expect(required.isSubset(of: names))
    }

    struct Difference: Sendable, CustomTestStringConvertible {
        var name: String
        var expected: [String]

        var testDescription: String { name }

        init(_ name: String, _ expected: [String]) {
            self.name = name
            self.expected = expected
        }
    }

    /// Where we follow RFC 5545 and the web client instead of the server (ADR-0170, server
    /// finding 50). Each row fails when the server starts to agree, so it can move to the test
    /// above.
    static let differences: [Difference] = [
        // The server drops the rule as soon as there is an RDATE.
        .init(
            "rfc-dates-and-rule",
            ["20270104T070000Z", "20270111T070000Z", "20270118T070000Z", "20270125T070000Z", "20270210T070000Z"]
        ),
        .init("rfc-date-period", ["20270104T070000Z", "20270210T080000Z"]),
        // BY… parts it reads and then ignores.
        .init("rfc-monthly-in-months", ["20270115T070000Z", "20270615T060000Z"]),
        .init(
            "rfc-weekly-in-month",
            ["20270601T060000Z", "20270608T060000Z", "20270615T060000Z", "20270622T060000Z", "20270629T060000Z"]
        ),
        .init(
            "rfc-daily-on-month-days",
            ["20270101T070000Z", "20270115T070000Z", "20270201T070000Z", "20270215T070000Z"]
        ),
        .init("rfc-yearly-day-without-month", ["20270104T070000Z", "20271227T070000Z"]),
        .init("rfc-yearly-twentieth-monday", ["20270517T060000Z", "20280515T060000Z"]),
        // After the skipped hour it never comes back to 02:30.
        .init(
            "rfc-daily-workdays-gap",
            ["20270327T013000Z", "20270328T013000Z", "20270329T003000Z", "20270330T003000Z"]
        ),
        // PHP turns a date that does not exist into another one.
        .init("rfc-yearly-month-day-overflow", ["20270131T070000Z", "20270331T060000Z"]),
        .init("rfc-day-366", ["20281231T070000Z", "20321231T070000Z"]),
        // Without BYDAY a week means DTSTART's weekday, not Monday; week -1 is the last one.
        .init("rfc-week-number-default-day", ["20270519T060000Z", "20280517T060000Z", "20290516T060000Z"]),
        .init("rfc-last-week-number", ["20271227T070000Z", "20281225T070000Z", "20291224T070000Z"]),
        // 02:30 happens twice that night. The RFC means the first one. PHP reads the second in
        // zones east of Greenwich and the first in those west of it.
        .init("rfc-repeated-hour", ["20271030T003000Z", "20271031T003000Z", "20271101T013000Z"]),
        // The server repeats DTSTART five times.
        .init(
            "rfc-minutely",
            ["20270104T070000Z", "20270104T073000Z", "20270104T080000Z", "20270104T083000Z", "20270104T090000Z"]
        ),
        .init("rfc-zero-length-at-start", ["20270105T080000Z", "20270106T080000Z", "20270107T080000Z"]),
        // The object's own VTIMEZONE: +03:30, and +04:30 from 2 April. The server reads UTC.
        .init(
            "rfc-custom-zone",
            ["20270326T063000Z", "20270402T053000Z", "20270409T053000Z", "20270416T053000Z"]
        ),
        .init(
            "rfc-this-and-future",
            [
                "20270104T090000Z", "20270111T090000Z", "20270119T130000Z", "20270126T130000Z",
                "20270202T130000Z", "20270209T130000Z",
            ]
        ),
    ]

    @Test("documented differences", arguments: differences)
    func followsTheRFC(_ difference: Difference) throws {
        let (name, expected) = (difference.name, difference.expected)
        let series = try #require(try Self.recorded().first { $0.name == name })
        let ours = try series.calendar().occurrences(in: series.range(), displayZone: .gmt)
        #expect(ours.occurrences.map { Moment.text($0.start) } == expected)
        if series.step == "expand" && series.status == 207 {
            let server = try series.serverAnswer().map { String($0.prefix(16)) }
            #expect(server != expected, "the server agrees now")
        }
    }

    @Test func aRuleWeCannotExpandIsShownOnceAndNeverRewritten() throws {
        let series = try #require(try Self.recorded().first { $0.name == "rfc-unsupported-rule" })
        let calendar = try series.calendar()
        let expansion = try calendar.occurrences(in: series.range(), displayZone: .gmt)
        #expect(expansion.occurrences.map { Moment.text($0.start) } == ["20270131T070000Z"])
        #expect(expansion.unsupportedRule == "RSCALE=GREGORIAN;FREQ=MONTHLY;SKIP=FORWARD")

        let id = try #require(expansion.occurrences.first?.recurrenceID)
        #expect(calendar.scopes(for: id) == [.series])
        var edited = try #require(calendar.component(at: id))
        edited.setProperty(
            "DTSTART", to: "20270131T090000", parameters: [DirectoryParameter(name: "TZID", values: ["Europe/Berlin"])])
        let edit = try calendar.changing(id, to: edited, scope: .series)
        guard case .updated(let result) = edit else {
            Issue.record("expected one object")
            return
        }
        #expect(result.root.lines().contains("RRULE:RSCALE=GREGORIAN;FREQ=MONTHLY;SKIP=FORWARD"))
    }

    /// The server answers this one with a 500 after running into its own limit of 3,500.
    @Test func everySecondWithoutAnEndStopsAtTheLimit() throws {
        let series = try #require(try Self.recorded().first { $0.name == "rfc-secondly" })
        #expect(series.status == 500)
        let calendar = try series.calendar()
        // Seventy years after it began: the walk has to jump, not count two billion seconds.
        let range = try Moment.date("20970101T000000Z")..<Moment.date("20970201T000000Z")
        let clock = ContinuousClock()
        var expansion = ICalExpansion()
        let elapsed = clock.measure { expansion = calendar.occurrences(in: range, displayZone: .gmt, limit: 5_000) }
        #expect(expansion.occurrences.count == 5_000)
        #expect(expansion.isTruncated)
        #expect(expansion.occurrences.last.map { Moment.text($0.start) } == "20970101T011820Z")
        #expect(calendar.bounds()?.lastEnd == nil)
        // Generous, so a loaded machine passes; the measured number is in ADR-0170.
        #expect(elapsed < .seconds(2), "took \(elapsed)")
    }
}

/// Times in tests, written as iCalendar UTC text.
enum Moment {
    static func date(_ text: String) throws -> Date {
        try #require(ICalDateTime(raw: text).date)
    }

    static func text(_ date: Date) -> String { ICalDateTime.utc(date).raw }
}
