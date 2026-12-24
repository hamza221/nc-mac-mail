// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailFixtures
import Testing

@testable import NCMailCore

@Suite("Alarms and free/busy")
struct ICalAlarmTests {
    private static func alarmTimes(_ lines: String..., zone: TimeZone = .gmt) throws -> [String] {
        let body =
            ["BEGIN:VCALENDAR", "VERSION:2.0", "BEGIN:VEVENT", "UID:u"] + lines + ["END:VEVENT", "END:VCALENDAR"]
        let calendar = try ICalendar.parse(body.joined(separator: "\r\n"))
        let range = try Moment.date("20270327T120000Z")..<Moment.date("20270329T120000Z")
        return calendar.occurrences(in: range, displayZone: zone).occurrences
            .flatMap(\.alarmTimes).map { Moment.text($0.date) }
    }

    @Test(arguments: [
        ("-PT15M", 0, -900), ("P1D", 1, 0), ("-P2W", -14, 0), ("P1DT2H3M4S", 1, 7_384), ("PT0S", 0, 0),
        ("+PT1H", 0, 3_600),
    ])
    func durationsReadAndWrite(_ raw: String, _ days: Int, _ seconds: Int) throws {
        let duration = try #require(ICalDuration(raw))
        #expect(duration == ICalDuration(days: days, seconds: seconds))
        #expect(duration.rawValue == raw.replacingOccurrences(of: "+", with: ""))
    }

    @Test(arguments: ["", "P", "PT", "15M", "P15", "PT5", "P1H", "PT1D", "-P99999999999D"])
    func durationsRefuseNonsense(_ raw: String) {
        #expect(ICalDuration(raw) == nil)
    }

    @Test func relativeAlarmsFollowTheOccurrence() throws {
        // Sunday 28 March: the clocks change at 01:00 UTC, before the event. A day before is the
        // same clock time, 24 hours before is not.
        #expect(
            try Self.alarmTimes(
                "DTSTART;TZID=Europe/Berlin:20270327T093000", "DTEND;TZID=Europe/Berlin:20270327T103000",
                "RRULE:FREQ=WEEKLY;BYDAY=SU",
                "BEGIN:VALARM", "ACTION:DISPLAY", "TRIGGER:-P1D", "END:VALARM",
                "BEGIN:VALARM", "ACTION:DISPLAY", "TRIGGER:-PT24H", "END:VALARM",
                "BEGIN:VALARM", "ACTION:AUDIO", "TRIGGER;RELATED=END:PT5M", "END:VALARM"
            ) == ["20270327T073000Z", "20270327T083000Z", "20270328T083500Z"])
    }

    @Test func allDayAlarmsAreMeasuredOnTheClock() throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        #expect(
            try Self.alarmTimes(
                "DTSTART;VALUE=DATE:20270328", "BEGIN:VALARM", "ACTION:DISPLAY", "TRIGGER:PT9H", "END:VALARM",
                zone: berlin
            ) == ["20270328T070000Z"])
    }

    @Test func fixedAndRepeatingAlarms() throws {
        #expect(
            try Self.alarmTimes(
                "DTSTART:20270328T100000Z",
                "BEGIN:VALARM", "ACTION:DISPLAY", "TRIGGER;VALUE=DATE-TIME:20270301T080000Z", "END:VALARM",
                "BEGIN:VALARM", "ACTION:X-LIGHT", "TRIGGER:-PT10M", "REPEAT:2", "DURATION:PT5M", "END:VALARM",
                "BEGIN:VALARM", "ACTION:DISPLAY", "TRIGGER:whenever", "END:VALARM"
            ) == ["20270301T080000Z", "20270328T095000Z", "20270328T095500Z", "20270328T100000Z"])
    }

    @Test func writingAlarmsKeepsWhatOthersWrote() throws {
        var component = ICalComponent(name: "VEVENT")
        var foreign = ICalComponent(name: "VALARM")
        foreign.addProperty(DirectoryProperty(name: "ACTION", value: "X-LIGHT"))
        foreign.addProperty(DirectoryProperty(name: "TRIGGER", value: "-PT900S"))
        foreign.addProperty(DirectoryProperty(name: "X-COLOR", value: "blue"))
        component.components = [ICalComponent(name: "VLOCATION"), foreign]

        var alarms = component.alarms
        #expect(alarms.first?.action == .other("X-LIGHT"))
        // Setting what is already there does not respell it.
        alarms[0].trigger = .beforeOrAfterStart(ICalDuration(seconds: -900))
        alarms.append(
            ICalAlarm(
                action: .email, trigger: .beforeOrAfterEnd(ICalDuration(days: -1)), description: "Soon, very",
                summary: "Reminder", attendees: ["user@example.com"]))
        component.alarms = alarms
        #expect(
            component.lines() == [
                "BEGIN:VEVENT", "BEGIN:VLOCATION", "END:VLOCATION",
                "BEGIN:VALARM", "ACTION:X-LIGHT", "TRIGGER:-PT900S", "X-COLOR:blue", "END:VALARM",
                "BEGIN:VALARM", "ACTION:EMAIL", "TRIGGER;RELATED=END:-P1D", "DESCRIPTION:Soon\\, very",
                "SUMMARY:Reminder", "ATTENDEE:mailto:user@example.com", "END:VALARM", "END:VEVENT",
            ])
        alarms[1].trigger = .at(.utc(try Moment.date("20270328T080000Z")))
        #expect(
            alarms[1].component.property("TRIGGER")?.serializedLine == "TRIGGER;VALUE=DATE-TIME:20270328T080000Z")
    }

    // MARK: - Free/busy

    /// The recorded request is the one the server answered, so ours has to equal it.
    @Test func buildsTheRequestTheServerAnswers() throws {
        let recorded = try ICalendar.parse(try FixtureBytes.data("ical-freebusy-request.ics"))
        let request = ICalendar.freeBusyRequest(
            organizer: "user@example.com",
            attendees: ["mailto:user@example.com", "nobody@example.org"],
            range: try Moment.date("20330207T000000Z")..<Moment.date("20330209T000000Z"),
            uid: "ncmail-ws45-freebusy",
            timestamp: try Moment.date("20261224T000000Z"))
        #expect(request.method == "REQUEST")
        #expect(
            request.root.components.first?.lines().sorted() == recorded.root.components.first?.lines().sorted())
    }

    @Test func readsTheServersAnswer() throws {
        let reply = try ICalendar.parse(try FixtureBytes.data("ical-freebusy-reply.ics"))
        let answer = try #require(reply.freeBusy.first)
        #expect(answer.attendee?.email == "user@example.com")
        #expect(
            answer.periods.map { "\(Moment.text($0.range.lowerBound)) \($0.kind)" } == [
                "20330207T090000Z busy", "20330207T130000Z tentative", "20330208T090000Z busy",
            ])
        func hours(_ from: String, _ to: String) throws -> Range<Date> { try Moment.date(from)..<Moment.date(to) }
        #expect(!answer.isFree(during: try hours("20330207T093000Z", "20330207T110000Z")))
        #expect(answer.isFree(during: try hours("20330207T100000Z", "20330207T130000Z")))
        #expect(!answer.isFree(during: try hours("20330207T133000Z", "20330207T134500Z")))
    }

    @Test func periodsMayBeWrittenAsDurationsAndUnknownKindsAreBusy() throws {
        let component = ICalComponent(
            name: "VFREEBUSY",
            properties: [
                DirectoryProperty(
                    name: "FREEBUSY", parameters: [DirectoryParameter(name: "FBTYPE", values: ["X-TRAVEL"])],
                    value: "20330207T090000Z/PT30M,nonsense,20330207T080000Z/20330207T070000Z")
            ])
        let answer = ICalFreeBusy(component: component)
        #expect(answer.periods.map(\.kind) == [.other("X-TRAVEL")])
        #expect(!answer.isFree(during: try Moment.date("20330207T092000Z")..<Moment.date("20330207T100000Z")))
        #expect(answer.isFree(during: try Moment.date("20330207T093000Z")..<Moment.date("20330207T100000Z")))
    }
}
