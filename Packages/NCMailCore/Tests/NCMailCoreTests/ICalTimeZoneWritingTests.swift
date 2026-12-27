// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing

@testable import NCMailCore

@Suite("Writing time zones")
struct ICalTimeZoneWritingTests {
    private static func event(_ lines: String...) throws -> ICalendar {
        let text =
            ["BEGIN:VCALENDAR", "VERSION:2.0", "BEGIN:VEVENT", "UID:a", "DTSTAMP:20270101T000000Z"] + lines
            + ["END:VEVENT", "END:VCALENDAR", ""]
        return try ICalendar.parse(text.joined(separator: "\r\n"))
    }

    private static func seconds(_ text: String) throws -> Int { try #require(CivilTime.parse(text)).wall }

    /// The written zone under a name nobody knows, so that a reader has nothing but the text.
    private static func anonymous(_ calendar: ICalendar) throws -> ICalendar {
        let text = String(decoding: calendar.serialize(), as: UTF8.self)
            .replacingOccurrences(of: "Europe/Berlin", with: "X-Somewhere")
        #expect(TimeZone(identifier: "X-Somewhere") == nil)
        return try ICalendar.parse(text)
    }

    @Test func isTheKnownRuleOfTheZone() throws {
        var calendar = try Self.event("DTSTART;TZID=Europe/Berlin:20270113T100000", "RRULE:FREQ=WEEKLY")
        calendar.addMissingTimeZones()
        let zone = try #require(calendar.timezones.first)
        #expect(
            zone.lines() == [
                "BEGIN:VTIMEZONE", "TZID:Europe/Berlin",
                "BEGIN:DAYLIGHT", "TZOFFSETFROM:+0100", "TZOFFSETTO:+0200", "DTSTART:20260329T020000",
                "RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU", "END:DAYLIGHT",
                "BEGIN:STANDARD", "TZOFFSETFROM:+0200", "TZOFFSETTO:+0100", "DTSTART:20261025T030000",
                "RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU", "END:STANDARD",
                "END:VTIMEZONE",
            ])
    }

    @Test("a series over both changes happens when the system's zone says")
    func occurrences() throws {
        var calendar = try Self.event(
            "DTSTART;TZID=Europe/Berlin:20270113T100000", "DTEND;TZID=Europe/Berlin:20270113T110000",
            "RRULE:FREQ=DAILY")
        calendar.addMissingTimeZones()
        let written = try Self.anonymous(calendar)
        let range =
            try Date(
                timeIntervalSince1970: TimeInterval(Self.seconds("20270101T000000")))..<Date(
                timeIntervalSince1970: TimeInterval(Self.seconds("20280101T000000")))
        let ours = written.occurrences(in: range, displayZone: .gmt).occurrences.map(\.start)
        let system = calendar.occurrences(in: range, displayZone: .gmt).occurrences.map(\.start)
        #expect(ours.count == 353)
        #expect(ours == system)
    }

    /// Every zone the system has, for fifty years: rules, single dates, zones that moved for
    /// good, half hours, and Ramadan.
    @Test func everyZoneReadsBackAsItself() throws {
        for start in ["20270113T100000", "20050601T100000"] {
            let first = try Self.seconds(start)
            for id in TimeZone.knownTimeZoneIdentifiers {
                let zone = try #require(TimeZone(identifier: id))
                let component = ICalComponent.timeZone(zone, id: id, from: first, to: nil)
                let table = try #require(ICalObservances(component), "\(id)")
                // Changes without a rule are written until 2060.
                let end = component.components.contains { $0.property("RDATE") != nil } ? 33 : 50
                var wrong: Int?
                for instant in stride(from: first, to: first + end * 365 * 86_400, by: 5 * 86_400) {
                    let expected = zone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(instant)))
                    if table.offset(at: instant) != expected, wrong == nil { wrong = instant }
                }
                #expect(wrong == nil, "\(id) from \(start)")
            }
        }
    }

    @Test func aSingleEventInThePastHasTheZoneOfItsTime() throws {
        // New York changed its rule in 2007.
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let first = try Self.seconds("20060401T120000")
        let component = ICalComponent.timeZone(zone, id: "America/New_York", from: first, to: first + 3_600)
        let rules = component.components.compactMap { $0.property("RRULE")?.rawValue }
        #expect(
            rules.sorted() == ["FREQ=YEARLY;BYMONTH=11;BYDAY=1SU", "FREQ=YEARLY;BYMONTH=3;BYDAY=2SU"])
    }

    @Test func onlyMissingZonesAreAdded() throws {
        var carried = try Self.event(
            "DTSTART;TZID=Europe/Berlin:20270113T100000", "DTEND;TZID=Asia/Tokyo:20270113T200000")
        carried.addMissingTimeZones()
        #expect(carried.timezones.compactMap { $0.property("TZID")?.rawValue } == ["Europe/Berlin", "Asia/Tokyo"])
        #expect(carried.root.components.last?.name == "VEVENT")
        let before = carried
        carried.addMissingTimeZones()
        #expect(carried == before)

        for line in [
            "DTSTART:20270113T100000Z", "DTSTART:20270113T100000", "DTSTART;TZID=Nowhere/Land:20270113T100000",
        ] {
            var calendar = try Self.event(line)
            let before = calendar
            calendar.addMissingTimeZones()
            #expect(calendar == before)
        }
    }

    @Test func bothHalvesOfASplitHaveTheirZones() throws {
        let calendar = try Self.event("DTSTART;TZID=Europe/Berlin:20270113T100000", "RRULE:FREQ=WEEKLY")
        let id = ICalRecurrenceID(rawValue: "20270120T090000Z")
        var edited = try #require(calendar.component(at: id))
        edited.setText("SUMMARY", to: "Later")
        let edit = try calendar.changing(id, to: edited, scope: .future).addingMissingTimeZones()
        guard case .split(let original, let future) = edit else {
            Issue.record("not split")
            return
        }
        #expect(original.timezones.count == 1)
        #expect(future.timezones.count == 1)
    }
}
