// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import Testing

@testable import NextcloudMail

/// What counts as being busy (ADR-0216).
@Suite("Overlaps")
@MainActor
struct CalendarBusyTests {
    private static let time = ["DTSTART;TZID=Europe/Berlin:20270114T103000", "DURATION:PT1H"]

    /// The titles in the way of 10:00 to 11:00 on 14 January.
    private func clashes(_ mirror: CalendarMirrorFixture, ignoring uid: String? = nil) async throws -> [String] {
        let grid = try GridFixture()
        let shell = CalendarShell(store: mirror.store, clock: mirror.clock)
        shell.catalog.watch(mirror.logins.map { ($0.sessionId, $0.identity) })
        #expect(
            await waitUntil { shell.catalog.isLoaded && shell.catalog.logins.allSatisfy { !$0.addresses.isEmpty } })
        let query = CalendarBusyQuery(
            times: [DateInterval(start: try grid.date("2027-01-14 10:00"), duration: 3_600)], uid: uid,
            logins: shell.catalog.logins, timeZone: grid.calendar.timeZone)
        var found: [[CalendarClash]]?
        let task = Task { await shell.followBusy(query) { found = $0 } }
        defer { task.cancel() }
        #expect(await waitUntil { found != nil })
        return found?.first?.map(\.title) ?? []
    }

    @Test("events, series and all-day events are in the way, in every login")
    func overlaps() async throws {
        let mirror = try await CalendarMirrorFixture(logins: ["lorelai", "rory"])
        let home = try await mirror.calendar("Home")
        let yale = try await mirror.calendar("Yale", login: 1)
        try await mirror.add("a", ["SUMMARY:Supplier"] + Self.time, to: home)
        try await mirror.add(
            "b",
            ["SUMMARY:Stand-up", "DTSTART;TZID=Europe/Berlin:20261201T094500", "DURATION:PT30M", "RRULE:FREQ=DAILY"],
            to: home)
        try await mirror.add(
            "c", ["SUMMARY:Fair", "DTSTART;VALUE=DATE:20270113", "DTEND;VALUE=DATE:20270115"], to: home)
        try await mirror.add("d", ["SUMMARY:Seminar"] + Self.time, to: yale)
        #expect(try await clashes(mirror) == ["Fair", "Stand-up", "Seminar", "Supplier"])
    }

    @Test("what does not make the user busy")
    func notBusy() async throws {
        let mirror = try await CalendarMirrorFixture()
        let home = try await mirror.calendar("Home")
        let me = "mailto:\(CalendarMirrorFixture.ownAddress)"
        let organizer = "ORGANIZER:mailto:sookie@example.invalid"
        try await mirror.add("free", ["TRANSP:TRANSPARENT"] + Self.time, to: home)
        try await mirror.add("cancelled", ["STATUS:CANCELLED"] + Self.time, to: home)
        try await mirror.add("declined", [organizer, "ATTENDEE;PARTSTAT=DECLINED:\(me)"] + Self.time, to: home)
        try await mirror.add("task", ["DUE;TZID=Europe/Berlin:20270114T103000"], to: home, component: "VTODO")
        try await mirror.add("itself", Self.time, to: home)
        try await mirror.add(
            "before", ["DTSTART;TZID=Europe/Berlin:20270114T090000", "DURATION:PT1H"], to: home)
        try await mirror.add(
            "after", ["DTSTART;TZID=Europe/Berlin:20270114T110000", "DURATION:PT1H"], to: home)
        // Only this week was declined.
        try await mirror.add(
            "series",
            [
                organizer, "ATTENDEE;PARTSTAT=ACCEPTED:\(me)", "DTSTART;TZID=Europe/Berlin:20270107T100000",
                "DURATION:PT1H", "RRULE:FREQ=WEEKLY",
            ],
            to: home,
            others: [
                [
                    "RECURRENCE-ID;TZID=Europe/Berlin:20270114T100000", organizer, "ATTENDEE;PARTSTAT=DECLINED:\(me)",
                    "DTSTART;TZID=Europe/Berlin:20270114T100000", "DURATION:PT1H",
                ]
            ])
        for (name, change) in [
            ("Hidden", { $0.isEnabled = false }), ("Never busy", { $0.isTransparent = true }),
            ("Holidays", { $0.sourceURL = "https://example.invalid/h.ics" }),
            ("Front desk", { $0.delegatorURL = "/principals/users/michel/" }),
        ] as [(String, (inout CalendarRecord) -> Void)] {
            let calendar = try await mirror.calendar(name, change: change)
            try await mirror.add("in \(name)", ["SUMMARY:\(name)"] + Self.time, to: calendar)
        }
        #expect(try await clashes(mirror, ignoring: "itself").isEmpty)
        #expect(try await clashes(mirror) == ["Untitled event"])
    }

    @Test("an event in two calendars is in the way once, and an unanswered one is too")
    func countedOnce() async throws {
        let mirror = try await CalendarMirrorFixture()
        let home = try await mirror.calendar("Home")
        let family = try await mirror.calendar("Family") { $0.sharedBy = "/principals/users/luke/" }
        let lines = [
            "SUMMARY:Wine", "ORGANIZER:mailto:sookie@example.invalid",
            "ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:\(CalendarMirrorFixture.ownAddress)",
        ]
        try await mirror.add("wine", lines + Self.time, to: home)
        try await mirror.add("wine", lines + Self.time, to: family)
        #expect(try await clashes(mirror) == ["Wine"])
    }

    @Test("the words")
    func words() throws {
        let grid = try GridFixture()
        let when = EventWhen(calendar: grid.calendar, locale: Locale(identifier: "en_GB"))
        func clash(_ title: String) throws -> CalendarClash {
            CalendarClash(title: title, start: try grid.date("2027-01-14"), end: try grid.date("2027-01-14 01:00"))
        }
        let (a, b, c, d) = (try clash("A"), try clash("B"), try clash("C"), try clash("D"))
        #expect(ClashText.overlaps([]) == "You are free")
        #expect(ClashText.overlaps([a]) == "Overlaps “A”")
        #expect(ClashText.overlaps([a, b]) == "Overlaps “A” and “B”")
        #expect(ClashText.overlaps([a, b, c, d]) == "Overlaps “A”, “B” and 2 more")
        let dates = [
            try grid.date("2027-01-14 10:00"), try grid.date("2027-01-21 10:00"), try grid.date("2027-01-28 10:00"),
        ]
        #expect(ClashText.overlaps([[], [], []], on: dates, when: when) == "You are free on the next 3 dates")
        #expect(
            ClashText.overlaps([[], [b], []], on: dates, when: when)
                == "1 of the next 3 dates overlaps “B”, on Thu 21 Jan")
        #expect(
            ClashText.overlaps([[], [b], [a]], on: dates, when: when)
                == "2 of the next 3 dates overlap, first “B” on Thu 21 Jan")
    }
}
