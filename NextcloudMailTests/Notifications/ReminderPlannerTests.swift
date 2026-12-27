// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import Testing

@testable import NextcloudMail

/// What would ring, from events in a mirror and a moment the test names.
@MainActor
struct ReminderFixture {
    let mirror: CalendarMirrorFixture
    let calendar: Int64
    let zone: String

    static let alarm = ["BEGIN:VALARM", "ACTION:DISPLAY", "TRIGGER:-PT15M", "END:VALARM"]

    init(zone: String = "Europe/Berlin", logins: [String] = ["lorelai"]) async throws {
        mirror = try await CalendarMirrorFixture(logins: logins)
        calendar = try await mirror.calendar("Dragonfly Inn")
        self.zone = zone
    }

    static func alarm(_ trigger: String, action: String = "DISPLAY", _ more: [String] = []) -> [String] {
        ["BEGIN:VALARM", "ACTION:\(action)", trigger] + more + ["END:VALARM"]
    }

    @discardableResult
    func add(
        _ uid: String, _ start: String, _ alarm: [String] = Self.alarm, _ lines: [String] = [], to other: Int64? = nil,
        component: String = "VEVENT", others: [[String]] = []
    ) async throws -> Int64 {
        try await mirror.add(
            uid, ["SUMMARY:\(uid)", "DTSTART\(start)"] + lines + alarm, to: other ?? calendar, component: component,
            others: others)
    }

    func planner(
        at now: String, zone other: String? = nil, addresses: Set<String> = [CalendarMirrorFixture.ownAddress],
        accounts: [EventReminder.LateReply.Account] = []
    ) throws -> ReminderPlanner {
        let grid = try GridFixture(zone: other ?? zone)
        let here = try GridFixture(zone: zone)
        let logins = mirror.logins.map {
            ($0.id, ReminderPlanner.Login(addresses: addresses, host: "cloud.example.invalid", accounts: accounts))
        }
        return ReminderPlanner(
            now: try here.date(now), calendar: grid.calendar, locale: Locale(identifier: "en_GB"),
            logins: Dictionary(uniqueKeysWithValues: logins))
    }

    func plan(
        at now: String, zone other: String? = nil, addresses: Set<String> = [CalendarMirrorFixture.ownAddress],
        accounts: [EventReminder.LateReply.Account] = [], snoozed: [EventReminder] = []
    ) async throws -> ReminderPlan {
        let planner = try planner(at: now, zone: other, addresses: addresses, accounts: accounts)
        return planner.plan(try await candidates(at: planner.now), snoozed: snoozed)
    }

    private func candidates(at now: Date) async throws -> [CalendarReminderCandidate] {
        for try await rows in mirror.store.observeCalendarReminderCandidates(
            overlapping: ReminderPlanner.range(at: now))
        {
            return rows
        }
        return []
    }

    func date(_ text: String, zone other: String? = nil) throws -> Date {
        try GridFixture(zone: other ?? zone).date(text)
    }
}

@Suite("Reminder planning")
@MainActor
struct ReminderPlannerTests {
    private static let now = "2027-01-14 09:00"

    @Test func aReminderSaysWhenAndWhere() async throws {
        let f = try await ReminderFixture()
        try await f.add(
            "Menu tasting", ";TZID=Europe/Berlin:20270114T100000", Self.quarter,
            ["DTEND;TZID=Europe/Berlin:20270114T110000", "LOCATION:Kitchen"])
        try await f.add("Tomorrow", ";TZID=Europe/Berlin:20270115T080000", ReminderFixture.alarm("TRIGGER:-PT12H"))
        let plan = try await f.plan(at: Self.now)
        #expect(plan.upcoming.map(\.title) == ["Menu tasting", "Tomorrow"])
        #expect(plan.upcoming.map(\.body) == ["10:00 – 11:00 · Kitchen", "Fri 15 Jan, 08:00"])
        #expect(
            try plan.upcoming.map(\.fireDate) == [f.date("2027-01-14 09:45"), f.date("2027-01-14 20:00")])
        #expect(plan.upcoming[0].actions == [.snooze, .open])
        #expect(plan.isComplete)
    }

    private static let quarter = ReminderFixture.alarm

    @Test func onlyTheNextFortyEightHours() async throws {
        let f = try await ReminderFixture()
        // The event is a week away and rings today; another is tomorrow and rang last week.
        try await f.add("A week before", ";TZID=Europe/Berlin:20270121T100000", ReminderFixture.alarm("TRIGGER:-P1W"))
        try await f.add("Rang", ";TZID=Europe/Berlin:20270115T100000", ReminderFixture.alarm("TRIGGER:-P1W"))
        try await f.add("In two days", ";TZID=Europe/Berlin:20270116T091000", Self.quarter)
        try await f.add("Later", ";TZID=Europe/Berlin:20270116T092000", Self.quarter)
        try await f.add("After it began", ";TZID=Europe/Berlin:20270114T080000", ReminderFixture.alarm("TRIGGER:PT2H"))
        let plan = try await f.plan(at: Self.now)
        #expect(plan.upcoming.map(\.title) == ["A week before", "After it began", "In two days"])
    }

    @Test func whatDoesNotRing() async throws {
        let f = try await ReminderFixture()
        let start = ";TZID=Europe/Berlin:20270114T120000"
        let me = "mailto:\(CalendarMirrorFixture.ownAddress)"
        try await f.add("Declined", start, Self.quarter, ["ATTENDEE;PARTSTAT=DECLINED:\(me)"])
        try await f.add("Cancelled", start, Self.quarter, ["STATUS:CANCELLED"])
        try await f.add("Email", start, ReminderFixture.alarm("TRIGGER:-PT15M", action: "EMAIL"))
        try await f.add("Unknown", start, ReminderFixture.alarm("TRIGGER:-PT15M", action: "X-LAMP"))
        try await f.add("Unreadable", start, ReminderFixture.alarm("TRIGGER:soon"))
        try await f.add("Done", start, Self.quarter, ["STATUS:COMPLETED"], component: "VTODO")
        try await f.add("All of it", start, Self.quarter, ["PERCENT-COMPLETE:100"], component: "VTODO")
        let muted = try await f.mirror.calendar("Muted") { $0.isMuted = true }
        try await f.add("Muted", start, to: muted)

        let hidden = try await f.mirror.calendar("Hidden") { $0.isEnabled = false }
        try await f.add("Hidden", start, to: hidden)
        try await f.add("Accepted", start, Self.quarter, ["ATTENDEE;PARTSTAT=ACCEPTED:\(me)"])
        try await f.add("Sound", start, ReminderFixture.alarm("TRIGGER:-PT15M", action: "AUDIO"))
        try await f.add("Task", start, Self.quarter, component: "VTODO")
        let plan = try await f.plan(at: Self.now)
        #expect(plan.upcoming.map(\.title) == ["Accepted", "Hidden", "Sound", "Task"])
        // Before the login's addresses are known, the mirror's own column answers.
        #expect(try await f.plan(at: Self.now, addresses: []).upcoming.count == 4)
    }

    /// One date of a series declined, cancelled or without an alarm says nothing about the others.
    @Test func aSeriesRingsPerDate() async throws {
        let f = try await ReminderFixture()
        let me = "mailto:\(CalendarMirrorFixture.ownAddress)"
        try await f.add(
            "Stand-up", ";TZID=Europe/Berlin:20270104T093000", Self.quarter,
            ["RRULE:FREQ=DAILY", "ATTENDEE;PARTSTAT=ACCEPTED:\(me)"],
            others: [
                [
                    "RECURRENCE-ID;TZID=Europe/Berlin:20270115T093000", "DTSTART;TZID=Europe/Berlin:20270115T093000",
                    "SUMMARY:Stand-up", "ATTENDEE;PARTSTAT=DECLINED:\(me)",
                ] + Self.quarter
            ])
        let plan = try await f.plan(at: Self.now)
        // The 16th at 09:15 is a quarter of an hour past the window.
        #expect(try plan.upcoming.map(\.fireDate) == [f.date("2027-01-14 09:15")])
        let next = try await f.plan(at: "2027-01-15 08:00")
        #expect(try next.upcoming.map(\.fireDate) == [f.date("2027-01-16 09:15")])
    }

    @Test func theCapKeepsTheEarliest() async throws {
        let f = try await ReminderFixture()
        try await f.add(
            "Bell", ":20270114T000000Z", ReminderFixture.alarm("TRIGGER:PT0S"), ["RRULE:FREQ=MINUTELY;INTERVAL=10"])
        let full = try await f.plan(at: Self.now)
        #expect(full.upcoming.count == ReminderPlanner.limit)
        #expect(!full.isComplete)
        #expect(try full.upcoming.first?.fireDate == f.date("2027-01-14 09:10"))
        #expect(try full.upcoming.last?.fireDate == f.date("2027-01-14 19:40"))
        // A snoozed one is kept and takes a place.
        let snoozed = try #require(full.upcoming.first).snoozed(until: try f.date("2027-01-14 09:20"))
        let plan = try await f.plan(at: "2027-01-14 09:12", snoozed: [snoozed])
        #expect(plan.snoozed == [snoozed])
        #expect(plan.upcoming.count == ReminderPlanner.limit - 1)
    }

    @Test func oneEventInTwoCalendarsRingsOnce() async throws {
        let f = try await ReminderFixture()
        let other = try await f.mirror.calendar("Kitchen")
        let start = ";TZID=Europe/Berlin:20270114T100000"
        try await f.add("Tasting", start, Self.quarter + ReminderFixture.alarm("TRIGGER:-PT15M", action: "AUDIO"))
        try await f.add("Tasting", start, to: other)
        #expect(try await f.plan(at: Self.now).upcoming.count == 1)
    }

    /// An alarm at a fixed date is on every occurrence of a series and rings once, for the next one.
    @Test func aFixedDateRingsOnce() async throws {
        let f = try await ReminderFixture()
        try await f.add(
            "Weekly", ";TZID=Europe/Berlin:20270104T100000",
            ReminderFixture.alarm("TRIGGER;VALUE=DATE-TIME:20270115T080000Z"), ["RRULE:FREQ=WEEKLY"])
        let plan = try await f.plan(at: Self.now)
        #expect(plan.upcoming.count == 1)
        #expect(try plan.upcoming.first?.occurrence.start == f.date("2027-01-18 10:00"))
    }

    @Test func aRepeatedAlarmRingsAgain() async throws {
        let f = try await ReminderFixture()
        try await f.add(
            "Oven", ";TZID=Europe/Berlin:20270114T100000",
            ReminderFixture.alarm("TRIGGER:-PT15M", ["REPEAT:2", "DURATION:PT5M"]))
        let plan = try await f.plan(at: Self.now)
        #expect(
            try plan.upcoming.map(\.fireDate) == ["09:45", "09:50", "09:55"].map { try f.date("2027-01-14 \($0)") })
    }

    // MARK: Clocks

    /// Berlin's clocks go from 02:00 to 03:00 on 28 March 2027 and back on 31 October.
    @Test(arguments: [("20270328", "2027-03-28", "2027-03-27 12:00"), ("20271031", "2027-10-31", "2027-10-30 12:00")])
    func anAllDayAlarmIsATimeOnTheClock(_ day: String, _ date: String, _ now: String) async throws {
        let f = try await ReminderFixture()
        let next = String(try #require(Int(day)) + (day == "20271031" ? 70 : 1))
        try await f.add("That day at nine", ";VALUE=DATE:\(day)", ReminderFixture.alarm("TRIGGER:PT9H"))
        try await f.add("The day before at nine", ";VALUE=DATE:\(next)", ReminderFixture.alarm("TRIGGER:-PT15H"))
        let plan = try await f.plan(at: now)
        #expect(plan.upcoming.count == 2)
        for reminder in plan.upcoming { #expect(try reminder.fireDate == f.date("\(date) 09:00")) }
        #expect(plan.upcoming.first { $0.title == "That day at nine" }?.body == "All day")
    }

    /// 02:30 does not exist that night, and becomes 03:30.
    @Test func aFloatingAlarmAcrossTheChange() async throws {
        let f = try await ReminderFixture()
        try await f.add("Alarm clock", ":20270328T073000", ReminderFixture.alarm("TRIGGER:-PT5H"))
        try await f.add("Medicine", ":20270328T073000", ReminderFixture.alarm("TRIGGER:-PT30M"))
        let plan = try await f.plan(at: "2027-03-27 12:00")
        #expect(
            try plan.upcoming.map(\.fireDate) == [f.date("2027-03-28 03:30"), f.date("2027-03-28 07:00")])
    }

    @Test func anotherTimeZone() async throws {
        let f = try await ReminderFixture()
        try await f.add("Meeting", ";TZID=Europe/Berlin:20270115T100000", Self.quarter)
        try await f.add("Wake up", ":20270115T073000", ReminderFixture.alarm("TRIGGER:PT0S"))
        try await f.add("Holiday", ";VALUE=DATE:20270115", ReminderFixture.alarm("TRIGGER:PT9H"))
        let berlin = try await f.plan(at: Self.now)
        let boston = try await f.plan(at: Self.now, zone: "America/New_York")
        func date(_ title: String, _ plan: ReminderPlan) -> Date? {
            plan.upcoming.first { $0.title == title }?.fireDate
        }
        #expect(date("Meeting", berlin) == date("Meeting", boston))
        #expect(try date("Wake up", boston) == f.date("2027-01-15 07:30", zone: "America/New_York"))
        #expect(try date("Wake up", berlin) == f.date("2027-01-15 07:30"))
        #expect(try date("Holiday", boston) == f.date("2027-01-15 09:00", zone: "America/New_York"))
        // The meeting stays, and says the time it is there.
        let changes = boston.changes(from: berlin.upcoming, now: try f.date(Self.now))
        #expect(changes.remove.count == 2)
        #expect(changes.add.count == 3)
        #expect(changes.add.first { $0.title == "Meeting" }?.body == "04:00")
    }

    // MARK: Two plans

    @Test func onlyTheDifferenceIsWritten() async throws {
        let f = try await ReminderFixture()
        try await f.add("Stays", ";TZID=Europe/Berlin:20270114T100000")
        try await f.add("Moves", ";TZID=Europe/Berlin:20270114T110000")
        try await f.add("Is renamed", ";TZID=Europe/Berlin:20270114T120000")
        let before = try await f.plan(at: Self.now)
        let none = before.changes(from: before.upcoming, now: try f.date(Self.now))
        #expect(none.remove.isEmpty && none.add.isEmpty)
        try await f.add("Moves", ";TZID=Europe/Berlin:20270114T140000")
        try await f.mirror.add(
            "Is renamed", ["SUMMARY:New name", "DTSTART;TZID=Europe/Berlin:20270114T120000"] + Self.quarter,
            to: f.calendar)
        let after = try await f.plan(at: Self.now)
        let changes = after.changes(from: before.upcoming, now: try f.date(Self.now))
        #expect(changes.remove == before.upcoming.filter { $0.title == "Moves" }.map(\.identifier))
        #expect(changes.add.map(\.title) == ["New name", "Moves"])
    }

    /// A Mac that slept through a reminder plans on waking, before macOS shows it.
    @Test func whatWasSleptThroughIsLeftAlone() async throws {
        let f = try await ReminderFixture()
        try await f.add("Slept", ";TZID=Europe/Berlin:20270114T100000")
        try await f.add("Deleted", ";TZID=Europe/Berlin:20270114T100000")
        let before = try await f.plan(at: Self.now)
        #expect(before.upcoming.count == 2)
        try await f.mirror.store.deleteCalendarObjects(hrefs: ["Deleted.ics"], calendarId: f.calendar)
        let after = try await f.plan(at: "2027-01-14 13:00")
        let changes = after.changes(from: before.upcoming, now: try f.date("2027-01-14 13:00"))
        #expect(changes.remove == before.upcoming.filter { $0.title == "Deleted" }.map(\.identifier))
        #expect(changes.add.isEmpty)
    }

    @Test func aSnoozedReminderFollowsItsEvent() async throws {
        let f = try await ReminderFixture()
        try await f.add("Tasting", ";TZID=Europe/Berlin:20270114T100000")
        let first = try #require(try await f.plan(at: Self.now).upcoming.first)
        let snoozed = first.snoozed(until: try f.date("2027-01-14 10:20"))
        #expect(snoozed.identifier != first.identifier)
        let later = "2027-01-14 10:05"
        #expect(try await f.plan(at: later, snoozed: [snoozed]).snoozed == [snoozed])

        try await f.mirror.add(
            "Tasting", ["SUMMARY:Wine tasting", "DTSTART;TZID=Europe/Berlin:20270114T100000"] + Self.quarter,
            to: f.calendar)
        #expect(try await f.plan(at: later, snoozed: [snoozed]).snoozed.map(\.title) == ["Wine tasting"])
        // Moved: the old time is wrong, and the new one has a reminder of its own.
        try await f.add("Tasting", ";TZID=Europe/Berlin:20270114T150000")
        let moved = try await f.plan(at: later, snoozed: [snoozed])
        #expect(moved.snoozed.isEmpty)
        #expect(moved.upcoming.count == 1)
        #expect(moved.changes(from: [snoozed], now: try f.date(later)).remove == [snoozed.identifier])
    }

    /// 5,000 events with an alarm, a year of a very busy calendar.
    @Test func planningAFullYearIsQuick() async throws {
        let f = try await ReminderFixture()
        let ics = { (index: Int) in
            """
            BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:\(index)\r\nSUMMARY:Event \(index)\r
            DTSTART:20270114T\(String(format: "%02d%02d", index / 60 % 24, index % 60))00Z\r\nBEGIN:VALARM\r
            ACTION:DISPLAY\r\nTRIGGER:-PT15M\r\nEND:VALARM\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n
            """
        }
        let start = Int64(try f.date("2027-01-14 00:00").timeIntervalSince1970)
        try await f.mirror.store.upsert(
            calendarObjects: (0..<5_000).map { index in
                CalendarObjectWrite(
                    href: "\(index).ics", uid: "\(index)", component: "VEVENT", ics: ics(index), firstStart: start,
                    lastEnd: start + 86_400)
            }, calendarId: f.calendar)
        let started = ContinuousClock.now
        let plan = try await f.plan(at: Self.now)
        FileHandle.standardError.write(Data("  [measured] plan of 5,000: \(ContinuousClock.now - started)\n".utf8))
        #expect(plan.upcoming.count == ReminderPlanner.limit)
    }
}
