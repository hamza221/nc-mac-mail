// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import Testing

@testable import NCMailSync

@Suite("An iCalendar object as a calendarObject row")
struct CalendarObjectMappingTests {
    private func row(_ lines: [String], own: Set<String> = ["me@example.com"]) throws -> CalendarObjectWrite? {
        let ics = (["BEGIN:VCALENDAR", "VERSION:2.0"] + lines + ["END:VCALENDAR", ""]).joined(separator: "\r\n")
        return CalendarObjectWrite(
            calendar: try ICalendar.parse(ics), ics: ics, href: "/a.ics", etag: "1", ownAddresses: own)
    }

    @Test func aSingleEventKeepsItsEndSoItIsNotReadAsEndless() throws {
        let row = try #require(
            try row([
                "BEGIN:VEVENT", "UID:a", "DTSTART:20270114T100000Z", "DTEND:20270114T110000Z",
                "SUMMARY:Menu\\, tasting",
                "END:VEVENT",
            ]))
        #expect(row.firstStart == 1_799_920_800)
        #expect(row.lastEnd == 1_799_924_400)
        #expect(row.summary == "Menu, tasting")
        #expect(!row.isAllDay)
    }

    @Test func anEndlessSeriesHasNoLastEnd() throws {
        let row = try #require(
            try row(["BEGIN:VEVENT", "UID:a", "DTSTART;VALUE=DATE:20270114", "RRULE:FREQ=WEEKLY", "END:VEVENT"]))
        #expect(row.firstStart != nil)
        #expect(row.lastEnd == nil)
        #expect(row.isAllDay)
    }

    @Test func theSeriesSpeaksForTheObjectEvenWhenAnOverrideComesFirst() throws {
        let row = try #require(
            try row([
                "BEGIN:VEVENT", "UID:a", "RECURRENCE-ID:20270121T100000Z", "DTSTART:20270121T120000Z", "SUMMARY:Moved",
                "LOCATION:Attic", "ATTENDEE;PARTSTAT=DECLINED:mailto:me@example.com",
                "ATTENDEE:mailto:guest@example.com", "END:VEVENT",
                "BEGIN:VEVENT", "UID:a", "DTSTART:20270114T100000Z", "RRULE:FREQ=WEEKLY;COUNT=3", "SUMMARY:Series",
                "LOCATION:Kitchen", "ORGANIZER;CN=Boss:mailto:boss@example.com",
                "ATTENDEE;PARTSTAT=ACCEPTED:mailto:ME@example.com", "END:VEVENT",
            ]))
        #expect(row.summary == "Series")
        #expect(row.ownPartstat == "ACCEPTED")
        #expect(row.attendees.map(\.email) == ["me@example.com", "boss@example.com", "guest@example.com"])
        #expect(row.attendees.map(\.isOrganizer) == [false, true, false])
        #expect(row.location?.contains("Attic") == true)
        #expect(row.location?.contains("Kitchen") == true)
    }

    @Test func anInvitationToOneDateIsReadFromItsOverrideAndCountsAsUnanswered() throws {
        let row = try #require(
            try row([
                "BEGIN:VEVENT", "UID:a", "RECURRENCE-ID:20270121T100000Z", "DTSTART:20270121T100000Z",
                "ATTENDEE:mailto:me@example.com", "END:VEVENT",
            ]))
        #expect(row.ownPartstat == "NEEDS-ACTION")
    }

    @Test func anUndatedTaskHasNoRangeAndFreeBusyIsNotAnObject() throws {
        let task = try #require(try row(["BEGIN:VTODO", "UID:t", "SUMMARY:Buy", "END:VTODO"]))
        #expect(task.component == "VTODO")
        #expect(task.firstStart == nil)
        #expect(task.lastEnd == nil)
        #expect(try row(["BEGIN:VFREEBUSY", "UID:f", "END:VFREEBUSY"]) == nil)
    }
}
