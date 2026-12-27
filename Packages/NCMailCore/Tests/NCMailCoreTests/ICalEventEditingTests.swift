// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing

@testable import NCMailCore

@Suite("Editing an event's lines")
struct ICalEventEditingTests {
    private static func component(_ lines: String...) throws -> ICalComponent {
        let text = ["BEGIN:VCALENDAR", "BEGIN:VEVENT"] + lines + ["END:VEVENT", "END:VCALENDAR", ""]
        return try #require(try ICalendar.parse(text.joined(separator: "\r\n")).events.first).component
    }

    private static func lines(_ component: ICalComponent) -> [String] { component.properties.map(\.serializedLine) }

    private static func at(_ text: String) throws -> Date {
        Date(timeIntervalSince1970: TimeInterval(try #require(CivilTime.parse(text)).wall))
    }

    /// Applies a change to the times and gives the lines after it.
    private static func edited(
        _ component: ICalComponent, _ change: (inout ICalEventTimes) throws -> Void
    ) throws -> [String] {
        var component = component
        let original = try #require(ICalEventTimes(component))
        var times = original
        try change(&times)
        times.write(to: &component, replacing: original)
        return lines(component)
    }

    // MARK: - Times

    @Test(
        "reading and writing changes nothing",
        arguments: [
            ["DTSTART;TZID=Europe/Berlin;X-A=b:20270113T100000", "DTEND;TZID=Asia/Tokyo:20270113T200000"],
            ["DTSTART:20270113T100000Z", "DURATION:PT1H30M"],
            ["DTSTART;VALUE=DATE:20270113", "DTEND;VALUE=DATE:20270115"],
            ["DTSTART;VALUE=DATE:20270113", "DURATION:P2D"],
            ["DTSTART;VALUE=DATE:20270113"], ["DTSTART:20270113T100000"],
        ])
    func untouched(_ times: [String]) throws {
        var component = ICalComponent(name: "VEVENT")
        component.properties = try times.map(ContentLine.parse)
        #expect(try Self.edited(component) { _ in } == times)
        // Away and back is no change either.
        #expect(
            try Self.edited(component) {
                let start = $0.start
                $0.setStart(start.addingTimeInterval(3_600))
                $0.setStart(start)
            } == times)
    }

    @Test func aNewStartKeepsTheLengthAndTheOtherParameters() throws {
        let zoned = try Self.component(
            "DTSTART;TZID=Europe/Berlin;X-A=b:20270113T100000", "DTEND;TZID=Asia/Tokyo:20270113T200000")
        #expect(
            try Self.edited(zoned) { $0.setStart(try Self.at("20270114T113000")) } == [
                "DTSTART;TZID=Europe/Berlin;X-A=b:20270114T113000", "DTEND;TZID=Asia/Tokyo:20270114T213000",
            ])
        let duration = try Self.component("DTSTART:20270113T100000Z", "DURATION:PT1H30M")
        #expect(
            try Self.edited(duration) { $0.setStart(try Self.at("20270114T100000")) } == [
                "DTSTART:20270114T100000Z", "DURATION:PT1H30M",
            ])
    }

    @Test func anotherEndReplacesTheDuration() throws {
        let duration = try Self.component("DTSTART:20270113T100000Z", "DURATION:PT1H30M", "SUMMARY:a")
        #expect(
            try Self.edited(duration) { $0.setEnd(try Self.at("20270113T120000")) } == [
                "DTSTART:20270113T100000Z", "DTEND:20270113T120000Z", "SUMMARY:a",
            ])
    }

    @Test func anEndBeforeTheStart() throws {
        var times = ICalEventTimes(
            start: try Self.at("20270113T220000"), end: try Self.at("20270113T230000"), isAllDay: false,
            zone: .named("Europe/Berlin"))
        times.setEnd(try Self.at("20270113T010000"))
        #expect(times.start == (try Self.at("20270113T220000")))
        #expect(times.end == (try Self.at("20270114T010000")))
        times.setEnd(try Self.at("20270110T100000"))
        #expect(times.start == (try Self.at("20270110T100000")))
        #expect(times.end == times.start)
    }

    @Test func aZoneChangesWhatTheClockHangsInAndNotTheClock() throws {
        let zoned = try Self.component(
            "DTSTART;TZID=Europe/Berlin:20270113T100000", "DTEND;TZID=Europe/Berlin:20270113T110000")
        #expect(
            try Self.edited(zoned) { $0.setEndZone(.named("Europe/London")) } == [
                "DTSTART;TZID=Europe/Berlin:20270113T100000", "DTEND;TZID=Europe/London:20270113T110000",
            ])
        #expect(
            try Self.edited(zoned) { $0.setStartZone(.floating) } == [
                "DTSTART:20270113T100000", "DTEND:20270113T110000",
            ])
        #expect(
            try Self.edited(zoned) {
                $0.setStartZone(.utc)
                $0.setEndZone(.utc)
            } == ["DTSTART:20270113T100000Z", "DTEND:20270113T110000Z"])
    }

    @Test func allDayAndBack() throws {
        let zoned = try Self.component(
            "DTSTART;TZID=Europe/Berlin:20270113T220000", "DTEND;TZID=Europe/Berlin:20270114T000000")
        #expect(
            try Self.edited(zoned) { $0.setAllDay(true, zone: .utc) } == [
                "DTSTART;VALUE=DATE:20270113", "DTEND;VALUE=DATE:20270114",
            ])
        let days = try Self.component("DTSTART;VALUE=DATE:20270113", "DURATION:P2D")
        #expect(
            try Self.edited(days) { $0.setAllDay(false, zone: .named("Europe/Berlin")) } == [
                "DTSTART;TZID=Europe/Berlin:20270113T100000", "DTEND;TZID=Europe/Berlin:20270114T110000",
            ])
        var times = try #require(ICalEventTimes(try Self.component("DTSTART:20270113T100000Z", "DURATION:PT1H")))
        let before = times
        times.setAllDay(true, zone: .utc)
        times.setAllDay(false, zone: .utc)
        #expect(times.isSameTime(as: before))
    }

    @Test func theIntervalIsWhatTheGridShows() throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let days = try #require(
            ICalEventTimes(try Self.component("DTSTART;VALUE=DATE:20270328", "DTEND;VALUE=DATE:20270329")))
        // The day the clocks change has 23 hours.
        #expect(days.interval(displayZone: berlin).duration == 23 * 3_600)
        let zoned = try #require(
            ICalEventTimes(
                try Self.component(
                    "DTSTART;TZID=Europe/Berlin:20270113T100000", "DTEND;TZID=Asia/Tokyo:20270113T200000")))
        #expect(zoned.interval(displayZone: .gmt).duration == 2 * 3_600)
    }

    // MARK: - Fields

    @Test func textDropsTheCopiesOfTheOldOne() throws {
        var component = try Self.component(
            "SUMMARY;LANGUAGE=de:Alt\\, neu", "DESCRIPTION;ALTREP=\"cid:1\":Old",
            "X-ALT-DESC;FMTTYPE=text/html:<p>Old</p>",
            "LOCATION:Library", "X-APPLE-STRUCTURED-LOCATION;VALUE=URI:geo:1,2")
        let before = Self.lines(component)
        component.setText("SUMMARY", to: "Alt, neu")
        component.setText("DESCRIPTION", to: "Old")
        #expect(Self.lines(component) == before)
        component.setText("DESCRIPTION", to: "New; line\nand more")
        component.setText("LOCATION", to: "")
        #expect(
            Self.lines(component) == ["SUMMARY;LANGUAGE=de:Alt\\, neu", "DESCRIPTION:New\\; line\\nand more"])
    }

    @Test func categoriesKeepTheLinesNobodyChanged() throws {
        var component = try Self.component(
            "CATEGORIES;LANGUAGE=en:Meeting,Travel", "SUMMARY:a", "CATEGORIES:R\\,D")
        #expect(component.categories == ["Meeting", "Travel", "R,D"])
        component.categories = ["Meeting", "R,D", "New, one"]
        #expect(
            Self.lines(component) == [
                "CATEGORIES;LANGUAGE=en:Meeting", "SUMMARY:a", "CATEGORIES:R\\,D", "CATEGORIES:New\\, one",
            ])
        component.categories = []
        #expect(Self.lines(component) == ["SUMMARY:a"])
    }

    @Test func attachmentsAreTheWebClients() throws {
        var component = try Self.component(
            "ATTACH;FMTTYPE=application/pdf;FILENAME=/Calendar/a.pdf;X-NC-FILE-ID=7;X-NC-HAS-PREVIEW=true:/index.php/f/7",
            "SUMMARY:a", "ATTACH;ENCODING=BASE64;VALUE=BINARY;X-FILENAME=b.txt:aGk=")
        #expect(component.attachments.map(\.name) == ["a.pdf", "b.txt"])
        #expect(component.attachments.map(\.link) == ["/index.php/f/7", nil])
        let kept = component.properties[2]
        var new = ICalAttachment(
            path: "/Q3, plan.odt", link: "https://x.invalid/f/9", type: nil, fileId: 9, hasPreview: false)
        #expect(!new.isShared)
        new.share(link: "https://x.invalid/s/abc")
        #expect(new.isShared)
        component.attachments = [ICalAttachment(property: kept), new]
        #expect(
            Self.lines(component) == [
                "SUMMARY:a", "ATTACH;ENCODING=BASE64;VALUE=BINARY;X-FILENAME=b.txt:aGk=",
                "ATTACH;FILENAME=\"/Q3, plan.odt\";X-NC-FILE-ID=9;X-NC-HAS-PREVIEW=false;X-NC-SHARED-TYPES=3:https://x.invalid/s/abc",
            ])
        #expect(try #require(component.attachments.last).name == "Q3, plan.odt")
    }

    @Test func aDuplicateIsAnEventOfItsOwn() throws {
        let calendar = try ICalendar.parse(
            [
                "BEGIN:VCALENDAR", "BEGIN:VEVENT", "UID:a", "DTSTART:20270113T100000Z", "RRULE:FREQ=DAILY",
                "EXDATE:20270114T100000Z", "SEQUENCE:4", "ORGANIZER:mailto:me@x.invalid",
                "ATTENDEE;PARTSTAT=ACCEPTED:mailto:you@x.invalid", "X-KEPT:1", "BEGIN:VALARM", "ACTION:DISPLAY",
                "TRIGGER:-PT5M", "END:VALARM", "END:VEVENT", "END:VCALENDAR", "",
            ].joined(separator: "\r\n"))
        let component = try #require(calendar.component(at: ICalRecurrenceID(rawValue: "20270115T100000Z")))
        let copy = calendar.duplicate(of: component, uid: "b", timestamp: try Self.at("20270101T000000"))
        #expect(
            Self.lines(try #require(copy.events.first).component) == [
                "UID:b", "DTSTART:20270115T100000Z", "SEQUENCE:0", "ORGANIZER:mailto:me@x.invalid",
                "ATTENDEE;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:you@x.invalid", "X-KEPT:1",
                "DTSTAMP:20270101T000000Z", "CREATED:20270101T000000Z",
            ])
        #expect(copy.events.first?.component.alarms.count == 1)
    }

    @Test func endingARepetitionLeavesOneEvent() throws {
        let calendar = try ICalendar.parse(
            [
                "BEGIN:VCALENDAR", "BEGIN:VEVENT", "UID:a", "DTSTART:20270113T100000Z", "RRULE:FREQ=DAILY",
                "EXDATE:20270114T100000Z", "END:VEVENT", "BEGIN:VEVENT", "UID:a", "RECURRENCE-ID:20270115T100000Z",
                "DTSTART:20270115T120000Z", "END:VEVENT", "END:VCALENDAR", "",
            ].joined(separator: "\r\n"))
        for (slot, isSplit) in [("20270113T100000Z", false), ("20270116T100000Z", true)] {
            let id = ICalRecurrenceID(rawValue: slot)
            var edited = try #require(calendar.component(at: id))
            edited.recurrence = nil
            switch try calendar.changing(id, to: edited, scope: isSplit ? .future : .series) {
            case .updated(let result):
                #expect(!isSplit)
                #expect(result.events.count == 1)
                #expect(result.events.first?.component.property("EXDATE") == nil)
            case .split(let original, let future):
                #expect(isSplit)
                #expect(original.events.count == 2)
                #expect(future.events.count == 1)
            case .deleted: Issue.record("deleted")
            }
        }
    }
}

/// Moving an event to a stretch of time, as Find a Time does.
@Suite("Event times: moved to a stretch")
struct ICalEventTimesMoveTests {
    private func component(_ lines: [String]) throws -> ICalComponent {
        let text = (["BEGIN:VCALENDAR", "BEGIN:VEVENT"] + lines + ["END:VEVENT", "END:VCALENDAR", ""])
            .joined(separator: "\r\n")
        return try #require(try ICalendar.parse(text).events.first).component
    }

    @Test(arguments: [
        (
            ["DTSTART;TZID=Asia/Tokyo:20270114T100000", "DTEND;TZID=Asia/Tokyo:20270114T110000"],
            ["20270115T220000", "20270115T233000"]
        ),
        (["DTSTART:20270114T100000Z", "DTEND:20270114T110000Z"], ["20270115T130000Z", "20270115T143000Z"]),
        // Floating is the user's own clock, in Berlin.
        (["DTSTART:20270114T100000", "DTEND:20270114T110000"], ["20270115T140000", "20270115T153000"]),
        (["DTSTART;VALUE=DATE:20270114", "DTEND;VALUE=DATE:20270115"], ["20270115", "20270116"]),
    ])
    func everyClock(_ lines: [String], _ expected: [String]) throws {
        var event = try component(lines)
        let original = try #require(ICalEventTimes(event))
        var times = original
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        // Friday 15 January, 14:00 to 15:30 in Berlin.
        let start = Date(timeIntervalSince1970: 1_800_018_000)
        times.move(to: DateInterval(start: start, duration: 5_400), displayZone: berlin)
        times.write(to: &event, replacing: original)
        #expect(["DTSTART", "DTEND"].map { event.property($0)?.rawValue } == expected)
    }
}
