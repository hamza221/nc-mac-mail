// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import Testing

@testable import NextcloudMail

@Suite("Calendar hints: rules")
@MainActor
struct CalendarHintsLogicTests {
    private let grid: GridFixture
    private let when: EventWhen

    init() throws {
        grid = try GridFixture()
        when = EventWhen(calendar: grid.calendar, locale: Locale(identifier: "en_GB"))
    }

    private func time(_ start: String, _ end: String) throws -> DateInterval {
        DateInterval(start: try grid.date(start), end: try grid.date(end))
    }

    @Test("a forwarded request must show the guest-list warning before it can be answered")
    func forwardedInvitationHasNoQuickReply() throws {
        let now = CalendarInvitationTests.before
        let reading = InvitationReading(
            try CalendarInvitationTests.uninvited(), addresses: CalendarInvitationTests.me,
            guest: CalendarInvitationTests.guest, now: now, timeZone: grid.calendar.timeZone)
        #expect(reading.state == .uninvited)
        #expect(InvitationChip(reading, now: now) == nil)
    }

    // MARK: Free time

    @Test("gaps lie in working hours, start on the quarter hour, are at least half an hour and still to come")
    func gaps() throws {
        let free = FreeTime(calendar: grid.calendar)
        let busy = [
            try time("2027-01-14 11:00", "2027-01-14 11:50"), try time("2027-01-14 08:00", "2027-01-14 09:30"),
            try time("2027-01-14 11:10", "2027-01-14 11:20"), try time("2027-01-14 12:15", "2027-01-14 16:30"),
            try time("2027-01-14 18:00", "2027-01-14 19:00"),
        ]
        let day = try grid.date("2027-01-14 13:00")
        #expect(
            free.gaps(on: day, busy: busy, now: try grid.date("2027-01-10")) == [
                try time("2027-01-14 09:30", "2027-01-14 11:00"), try time("2027-01-14 16:30", "2027-01-14 17:00"),
            ])
        #expect(
            free.gaps(on: day, busy: busy, now: try grid.date("2027-01-14 10:05"))
                == [
                    try time("2027-01-14 10:15", "2027-01-14 11:00"), try time("2027-01-14 16:30", "2027-01-14 17:00"),
                ])
        #expect(free.gaps(on: day, busy: [], now: try grid.date("2027-01-14 16:40")).isEmpty)
        #expect(free.gaps(on: day, busy: [], now: try grid.date("2027-01-14 18:00")).isEmpty)
    }

    @Test("the next free time skips full days and the weekend, and gives up after two weeks")
    func next() throws {
        let free = FreeTime(calendar: grid.calendar)
        let friday = try grid.date("2027-01-15 16:45")
        #expect(free.next(busy: [], now: friday) == (try time("2027-01-18 09:00", "2027-01-18 09:30")))
        let monday = try time("2027-01-18 00:00", "2027-01-19 00:00")
        #expect(free.next(busy: [monday], now: friday) == (try time("2027-01-19 09:00", "2027-01-19 09:30")))
        #expect(free.next(busy: [try time("2027-01-01 00:00", "2027-03-01 00:00")], now: friday) == nil)
    }

    // MARK: Snooze and send

    @Test("only what is still to come is offered to snooze until")
    func snooze() throws {
        let now = try grid.date("2027-01-14 10:40")
        func clash(_ title: String, _ start: String, _ end: String) throws -> CalendarClash {
            CalendarClash(title: title, start: try grid.date(start), end: try grid.date(end))
        }
        let today = [
            try clash("Over", "2027-01-14 09:00", "2027-01-14 10:00"),
            try clash("Board meeting", "2027-01-14 10:00", "2027-01-14 11:00"),
            try clash(String(repeating: "long ", count: 20), "2027-01-14 12:00", "2027-01-14 13:00"),
            try clash("Third", "2027-01-14 15:00", "2027-01-14 16:00"),
        ]
        let options = EventSnooze.afterEvents(today, now: now)
        #expect(options.map(\.date) == [today[1].end, today[2].end])
        #expect(options.first?.title == "After “Board meeting”")
        #expect(options.last?.title.hasSuffix("long\u{2026}”") == true)

        func morning(_ start: String, isAllDay: Bool = false) throws -> Date? {
            EventSnooze.morning(of: try grid.date(start), isAllDay: isAllDay, now: now, calendar: grid.calendar)?.date
        }
        #expect(try morning("2027-01-15 10:00") == grid.date("2027-01-15 08:00"))
        #expect(try morning("2027-01-15", isAllDay: true) == grid.date("2027-01-15 08:00"))
        #expect(try morning("2027-01-15 07:00") == nil)
        #expect(try morning("2027-01-14 15:00") == nil)
    }

    @Test("sending around a meeting is offered while there is time for it")
    func sendAround() throws {
        let meeting = ComposerHints.Meeting(
            name: "Sookie", start: try grid.date("2027-01-14 15:00"), end: try grid.date("2027-01-14 16:00"))
        #expect(
            SendAroundMeeting.options(meeting, now: try grid.date("2027-01-14 10:00")).map(\.date)
                == [try grid.date("2027-01-14 14:00"), meeting.end])
        #expect(
            SendAroundMeeting.options(meeting, now: try grid.date("2027-01-14 14:30")).map(\.title)
                == ["After your meeting with Sookie"])
        #expect(SendAroundMeeting.options(meeting, now: meeting.end).isEmpty)
    }

    // MARK: The times in a message

    @Test("offered times name their zone, once or for each when the clocks change between them")
    func freeTimes() throws {
        let winter = [
            try time("2027-01-14 10:00", "2027-01-14 11:30"), try time("2027-01-15 14:00", "2027-01-15 15:00"),
        ]
        let text = FreeTimesText(times: winter, when: when)
        #expect(text.heading == "I am free at these times (Berlin, GMT+1):")
        #expect(text.lines.count == 2 && text.lines.allSatisfy { !$0.contains("GMT") })
        #expect(text.lines.first?.contains("10:00") == true && text.lines.first?.contains("11:30") == true)
        #expect(text.html.contains("<ul><li>") && text.plain.contains("\n- "))

        let both = FreeTimesText(times: winter + [try time("2027-06-01 10:00", "2027-06-01 11:00")], when: when)
        #expect(both.heading == "I am free at these times (Berlin):")
        #expect(both.lines.map { String($0.suffix(5)) } == ["GMT+1", "GMT+1", "GMT+2"])
    }

    @Test("picked times that touch become one, and can be moved and taken away")
    func picks() throws {
        let hints = ComposerHints()
        let (ten, eleven) = (
            try time("2027-01-14 10:00", "2027-01-14 11:00"), try time("2027-01-14 11:00", "2027-01-14 12:00")
        )
        let late = try time("2027-01-14 15:00", "2027-01-14 16:00")
        hints.pick(late)
        hints.pick(ten)
        hints.pick(eleven)
        #expect(hints.picks == [try time("2027-01-14 10:00", "2027-01-14 12:00"), late])
        hints.move(late, to: ten)
        #expect(hints.picks == [try time("2027-01-14 10:00", "2027-01-14 12:00")])
        hints.pick(DateInterval(start: late.start, duration: 0))
        hints.unpick(try time("2027-01-14 10:00", "2027-01-14 12:00"))
        #expect(hints.picks.isEmpty)
    }

    // MARK: Teams

    @Test("a team invites its members with an address, and counts the ones without")
    func team() throws {
        let team = try TeamsListingTests.team(myLevel: 9)
        let me = try #require(team.members.first(where: team.isSelf))
        let users = team.members.filter { $0.kind == .user && !team.isSelf($0) && $0.levelValue > 0 }
        try #require(!users.isEmpty)
        let emails = Dictionary(
            users.map { ($0.userId, "\($0.userId)@example.invalid") }, uniquingKeysWith: { first, _ in first })
        let all = TeamInvitees(team, emails: emails.merging([me.userId: "me@example.invalid"]) { first, _ in first })
        #expect(Set(emails.values).isSubset(of: all.people.map(\.email)))
        #expect(!all.people.contains { $0.email == "me@example.invalid" })
        let none = TeamInvitees(team, emails: [:])
        #expect(none.unknown == all.unknown + users.count)
    }

    // MARK: Away

    @Test(arguments: [
        ("Vacation", true), ("Urlaub in Italien", true), ("Out of Office", true), ("Congés d’été", true),
        ("OOO", true), ("Menu tasting", false), ("Zoo", false), ("Kindergarten", false), ("Food photo", false),
    ])
    func awayWords(_ title: String, _ isAway: Bool) {
        #expect(AwayDays.isAway(title) == isAway)
    }

    @Test("only an all-day event is an absence, and its days are read as days")
    func awayDays() throws {
        let zone = grid.calendar.timeZone
        let week = try time("2027-02-01 00:00", "2027-02-08 00:00")
        let days = try #require(AwayDays(title: "Vacation", interval: week, isAllDay: true, timeZone: zone))
        #expect(days.first == CivilDay(year: 2027, month: 2, day: 1))
        #expect(days.last == CivilDay(year: 2027, month: 2, day: 7))
        #expect(AwayDays(title: "Vacation", interval: week, isAllDay: false, timeZone: zone) == nil)
        #expect(AwayDays(title: "Planning", interval: week, isAllDay: true, timeZone: zone) == nil)

        var draft = OutOfOfficeDraft(firstDay: .now)
        days.fill(&draft, in: zone)
        #expect(draft.mode == .on && AwayDays(draft, in: zone) == days)
        draft.lastDay = nil
        #expect(AwayDays(draft, in: zone) == nil)

        // As the server has it: the second midnight comes after the last day.
        let state = OutOfOfficeDraft.State(
            enabled: true, start: OutOfOfficeDraft.isoString(week.start), end: OutOfOfficeDraft.isoString(week.end))
        #expect(AwayDays(state, in: zone) == days)
        let endless = OutOfOfficeDraft.State(enabled: true, start: OutOfOfficeDraft.isoString(week.start))
        #expect(AwayDays(endless, in: zone)?.contains(days) == true)
    }
}
