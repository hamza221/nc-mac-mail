// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import Testing

@testable import NextcloudMail

/// What a card says once the calendar and the other messages are known (ADR-0215).
@Suite("Invitations and the calendar")
@MainActor
struct InvitationReadingTests {
    private typealias Fixture = MailCalendarFixture

    private func read(
        _ mail: String, held: String? = nil, others: [String] = [], now: String = "2027-01-05 09:00"
    ) throws -> InvitationReading {
        let grid = try GridFixture()
        return InvitationReading(
            try Fixture.invitation(mail),
            copies: try held.map {
                [InvitationReading.Copy(objectId: 1, calendarId: 7, calendar: try ICalendar.parse($0))]
            } ?? [],
            mails: try others.enumerated().map {
                .init(
                    messageId: Int64($0.offset), sentAt: Int64($0.offset),
                    invitation: try Fixture.invitation($0.element))
            },
            addresses: [Fixture.me], now: try grid.date(now), timeZone: grid.calendar.timeZone)
    }

    // MARK: Whose answer

    @Test("the answer given on any device is the calendar's")
    func answered() throws {
        let mail = Fixture.ics()
        #expect(try read(mail).state == .invited)
        #expect(try read(mail).isMissingFromCalendar)
        for (partstat, answer) in [
            ("ACCEPTED", ICalPartstat.accepted), ("DECLINED", .declined), ("TENTATIVE", .tentative),
        ] {
            let reading = try read(mail, held: Fixture.ics(method: nil, answer: partstat))
            #expect(reading.state == .answered(answer))
            #expect(reading.calendarId == 7)
            #expect(!reading.isMissingFromCalendar)
        }
        #expect(try read(mail, held: Fixture.ics(method: nil)).state == .invited)
        // Still answered when it is over; not answered, it is only over.
        #expect(
            try read(mail, held: Fixture.ics(method: nil, answer: "ACCEPTED"), now: "2027-02-01 09:00").state
                == .answered(.accepted))
        #expect(try read(mail, now: "2027-02-01 09:00").state == .past)
    }

    @Test("a colleague's copy in a shared calendar is not the user's answer")
    func somebodyElsesCopy() throws {
        let theirs = Fixture.ics(method: nil, answer: "ACCEPTED")
            .replacingOccurrences(of: Fixture.me, with: "michel@example.invalid")
        let reading = try read(Fixture.ics(), held: theirs)
        #expect(reading.state == .invited)
        #expect(reading.calendarId == nil)
    }

    // MARK: Versions

    @Test("a message older than the event shows the event as it is now, and says so")
    func stale() throws {
        let now = Fixture.ics(
            method: nil, start: "20270115T150000", end: "20270115T160000", sequence: 2, extra: ["LOCATION:Library"])
        let reading = try read(Fixture.ics(sequence: 1, extra: ["LOCATION:Kitchen"]), held: now)
        #expect(reading.isOutdated)
        #expect(reading.state == .invited)
        let grid = try GridFixture()
        #expect(reading.dates.map(\.start) == [try grid.date("2027-01-15 15:00")])
        #expect(reading.change?.time?.start == (try grid.date("2027-01-14 10:00")))
        #expect(reading.change?.location == "Kitchen")
        #expect(reading.change?.title == nil)
        // The same without a calendar, from the newer message.
        let mailed = try read(
            Fixture.ics(),
            others: [Fixture.ics(), Fixture.ics(start: "20270115T150000", end: "20270115T160000", sequence: 1)])
        #expect(mailed.isOutdated)
        #expect(mailed.dates == reading.dates)
    }

    @Test("a reschedule shows the old time, from the earlier message or the calendar")
    func rescheduled() throws {
        let old = Fixture.ics()
        let new = Fixture.ics(start: "20270115T150000", end: "20270115T160000", sequence: 1)
        let before = try GridFixture().date("2027-01-14 10:00")
        // The server has moved the event already, and asks again.
        let moved = try read(
            new, held: new.replacingOccurrences(of: "METHOD:REQUEST\r\n", with: ""), others: [old, new])
        #expect(moved.change?.time?.start == before)
        #expect(!moved.isOutdated)
        #expect(!moved.isMissingFromCalendar)
        // It has not: an answer to 10:00 is none to 15:00.
        let waiting = try read(new, held: Fixture.ics(method: nil, answer: "ACCEPTED"), others: [new])
        #expect(waiting.change?.time?.start == before)
        #expect(waiting.state == .invited)
        #expect(waiting.isMissingFromCalendar)
        // Only the title changed: the answer stands (ADR-0172).
        let renamed = try read(
            Fixture.ics(sequence: 1, title: "Second tasting"), held: Fixture.ics(method: nil, answer: "ACCEPTED"))
        #expect(renamed.state == .answered(.accepted))
        #expect(renamed.change == InvitationReading.Change(title: "Menu tasting"))
        #expect(try read(old, others: [old]).change == nil)
    }

    @Test("cancelled, by this message, a later one or the calendar")
    func cancelled() throws {
        let request = Fixture.ics()
        let cancel = Fixture.ics(method: "CANCEL", sequence: 1, extra: ["STATUS:CANCELLED"])
        #expect(try read(cancel).state == .cancelled)
        #expect(try read(cancel, held: Fixture.ics(method: nil, answer: "ACCEPTED")).state == .cancelled)
        #expect(try read(request, others: [request, cancel]).state == .cancelled)
        #expect(
            try read(request, held: Fixture.ics(method: nil, answer: "ACCEPTED", extra: ["STATUS:CANCELLED"])).state
                == .cancelled)
        // Some clients cancel without counting up.
        #expect(
            try read(request, held: Fixture.ics(method: nil), others: [request, Fixture.ics(method: "CANCEL")]).state
                == .cancelled)
        // It is on again.
        let again = try read(cancel, held: Fixture.ics(method: nil, sequence: 2))
        #expect(again.state == .informational)
        #expect(again.isOutdated)
    }

    @Test("cancelling one date does not cancel the series")
    func cancelledDate() throws {
        let date = "RECURRENCE-ID;TZID=Europe/Berlin:20270121T100000"
        let cancel = Fixture.ics(
            method: "CANCEL", start: "20270121T100000", end: "20270121T110000", sequence: 1, extra: [date])
        let series = Fixture.ics(extra: ["RRULE:FREQ=WEEKLY"])
        #expect(try read(series, others: [series, cancel]).state == .invited)
        #expect(
            try read(cancel, held: Fixture.ics(method: nil, answer: "ACCEPTED", extra: ["RRULE:FREQ=WEEKLY"])).state
                == .cancelled)
    }

    // MARK: Series

    @Test("a series shows its next ten dates, and what was answered for one of them")
    func series() throws {
        let rule = "RRULE:FREQ=WEEKLY;COUNT=30"
        let held = Fixture.ics(
            method: nil, answer: "ACCEPTED", extra: [rule],
            parts: [
                [
                    "RECURRENCE-ID;TZID=Europe/Berlin:20270121T100000", "DTSTART;TZID=Europe/Berlin:20270121T100000",
                    "DTEND;TZID=Europe/Berlin:20270121T110000", "ORGANIZER:mailto:\(Fixture.sookie)",
                    "ATTENDEE;PARTSTAT=DECLINED:mailto:\(Fixture.me)",
                ]
            ])
        let reading = try read(Fixture.ics(extra: [rule]), held: held, now: "2027-01-16 09:00")
        let grid = try GridFixture()
        #expect(reading.state == .answered(.accepted))
        #expect(reading.isRecurring)
        #expect(reading.dates.count == 10)
        #expect(reading.dates.first?.start == (try grid.date("2027-01-21 10:00")))
        #expect(reading.answeredDates.map(\.partstat) == [.declined])
        #expect(reading.answeredDates.first?.date.start == (try grid.date("2027-01-21 10:00")))

        let over = try read(Fixture.ics(extra: ["RRULE:FREQ=WEEKLY;COUNT=3"]), now: "2027-06-01 09:00")
        #expect(over.state == .past)
        #expect(over.dates.map(\.start) == [try grid.date("2027-01-28 10:00")])
    }

    @Test("an invitation to one date is about that date")
    func oneDate() throws {
        let mail = Fixture.ics(
            start: "20270121T150000", end: "20270121T160000", sequence: 1,
            extra: ["RECURRENCE-ID;TZID=Europe/Berlin:20270121T100000"])
        let held = Fixture.ics(method: nil, answer: "ACCEPTED", extra: ["RRULE:FREQ=WEEKLY"])
        let reading = try read(mail, held: held)
        #expect(reading.state == .invited)
        #expect(!reading.isRecurring)
        #expect(reading.change?.time?.start == (try GridFixture().date("2027-01-21 10:00")))
        // For the date where it was, the answer to the series counts.
        let same = Fixture.ics(
            start: "20270121T100000", end: "20270121T110000", extra: ["RECURRENCE-ID:20270121T090000Z"])
        #expect(try read(same, held: held).state == .answered(.accepted))
    }

    // MARK: Who has answered

    @Test("answers on the event, and in mail for whoever has none there")
    func guests() throws {
        func reply(_ email: String, _ partstat: String, sequence: Int = 0) -> String {
            [
                "BEGIN:VCALENDAR", "VERSION:2.0", "METHOD:REPLY", "BEGIN:VEVENT", "UID:tasting",
                "DTSTAMP:20270102T000000Z", "SEQUENCE:\(sequence)", "ORGANIZER:mailto:\(Fixture.me)",
                "ATTENDEE;PARTSTAT=\(partstat):mailto:\(email)", "END:VEVENT", "END:VCALENDAR", "",
            ].joined(separator: "\r\n")
        }
        // Lorelai organises this one.
        let held = Fixture.ics(method: nil)
            .replacingOccurrences(
                of: "ORGANIZER;CN=Sookie St. James:mailto:\(Fixture.sookie)", with: "ORGANIZER:mailto:\(Fixture.me)"
            )
            .replacingOccurrences(
                of: "ATTENDEE;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:\(Fixture.me)",
                with: "ATTENDEE;PARTSTAT=ACCEPTED:mailto:\(Fixture.sookie)")
        let answer = reply("luke@example.invalid", "DECLINED")
        let reading = try read(answer, held: held, others: [reply("luke@example.invalid", "ACCEPTED"), answer])
        #expect(reading.state == .replied(name: "luke@example.invalid", partstat: .declined))
        #expect(reading.guests == InvitationReading.Guests(accepted: 1, declined: 1))
        // The reply carries no title: the event has it.
        #expect(reading.event.summary == "Menu tasting")
        // The event says that Sookie accepts, whatever an older mail said.
        let sookie = try read(
            reply(Fixture.sookie, "DECLINED"), held: held, others: [reply(Fixture.sookie, "DECLINED")])
        #expect(sookie.guests == InvitationReading.Guests(accepted: 1, waiting: 1))
        // An answer to a time that is over with.
        let moved = held.replacingOccurrences(of: "SEQUENCE:0", with: "SEQUENCE:1")
        #expect(try read(answer, held: moved, others: [answer]).guests?.declined == 0)
        // An invitation is as old as its list.
        #expect(try read(Fixture.ics()).guests == nil)
        #expect(
            InvitationSummary.text(.init(accepted: 2, declined: 1, waiting: 1))
                == "4 attendees: 2 accepted, 1 declined, 1 has not answered")
    }
}
