// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import NextcloudUI
import Testing

@testable import NextcloudMail

@Suite("Calendar events")
@MainActor
struct CalendarEventsTests {
    private static let own = "ATTENDEE;PARTSTAT=%@:mailto:Lorelai@example.invalid"
    private static func own(_ answer: String) -> String { own.replacingOccurrences(of: "%@", with: answer) }
    private static let hours = ["DTSTART:20270114T090000Z", "DTEND:20270114T100000Z"]

    // MARK: Styles

    @Test("the user's own answer decides between invited, declined and tentative")
    func ownAnswers() async throws {
        let mirror = try await CalendarMirrorFixture()
        let calendar = try await mirror.calendar("Personal")
        for answer in ["NEEDS-ACTION", "DECLINED", "TENTATIVE", "ACCEPTED"] {
            try await mirror.add(
                answer, Self.hours + ["SUMMARY:\(answer)", "ORGANIZER:mailto:luke@example.invalid", Self.own(answer)],
                to: calendar)
        }
        let day = try await mirror.snapshot("2027-01-14", "2027-01-15")
        #expect(try day.item("NEEDS-ACTION").answer == .needsAction)
        #expect(try day.item("DECLINED").answer == .declined)
        #expect(try day.item("TENTATIVE").isTentative)
        #expect(try day.item("TENTATIVE").answer == .settled)
        #expect(try day.item("ACCEPTED").answer == .settled)
        #expect(try day.item("ACCEPTED").isTentative == false)
        #expect(day.items.allSatisfy { $0.hasAttendees })
    }

    @Test("status and transparency, and an event nobody was invited to")
    func statusAndTransparency() async throws {
        let mirror = try await CalendarMirrorFixture()
        let calendar = try await mirror.calendar("Personal")
        try await mirror.add("a", Self.hours + ["SUMMARY:Cancelled", "STATUS:CANCELLED"], to: calendar)
        try await mirror.add("b", Self.hours + ["SUMMARY:Maybe", "STATUS:TENTATIVE"], to: calendar)
        try await mirror.add("c", Self.hours + ["SUMMARY:Free", "TRANSP:TRANSPARENT"], to: calendar)
        try await mirror.add("d", Self.hours + ["SUMMARY:Busy", "TRANSP:OPAQUE", "LOCATION:Inn"], to: calendar)
        let day = try await mirror.snapshot("2027-01-14", "2027-01-15")
        #expect(try day.item("Cancelled").isCancelled)
        #expect(try day.item("Maybe").isTentative)
        #expect(try day.item("Free").isFree)
        let busy = try day.item("Busy")
        #expect(!busy.isFree && !busy.isTentative && !busy.isCancelled && !busy.hasAttendees)
        #expect(busy.location == "Inn")
        #expect(busy.calendarName == "Personal")
    }

    @Test("all declined is only for the organiser, and only when everybody did")
    func allDeclined() async throws {
        let mirror = try await CalendarMirrorFixture()
        let calendar = try await mirror.calendar("Personal")
        let mine = "ORGANIZER:mailto:lorelai@example.invalid"
        let luke = "ATTENDEE;PARTSTAT=DECLINED:mailto:luke@example.invalid"
        let sookie = "ATTENDEE;PARTSTAT=ACCEPTED:mailto:sookie@example.invalid"
        try await mirror.add("a", Self.hours + ["SUMMARY:Nobody", mine, luke], to: calendar)
        try await mirror.add("b", Self.hours + ["SUMMARY:Somebody", mine, luke, sookie], to: calendar)
        try await mirror.add(
            "c", Self.hours + ["SUMMARY:Not mine", "ORGANIZER:mailto:sookie@example.invalid", luke], to: calendar)
        let day = try await mirror.snapshot("2027-01-14", "2027-01-15")
        #expect(try day.item("Nobody").answer == .allDeclined)
        #expect(try day.item("Somebody").answer == .settled)
        #expect(try day.item("Not mine").answer == .settled)
    }

    @Test("an answer to one date of a series is that date's alone")
    func answerToOneDate() async throws {
        let mirror = try await CalendarMirrorFixture()
        let calendar = try await mirror.calendar("Personal")
        try await mirror.add(
            "series", Self.hours + ["SUMMARY:Stand-up", "RRULE:FREQ=DAILY", Self.own("ACCEPTED")], to: calendar,
            others: [
                [
                    "RECURRENCE-ID:20270115T090000Z", "DTSTART:20270115T090000Z", "DTEND:20270115T100000Z",
                    "SUMMARY:Stand-up", Self.own("DECLINED"),
                ]
            ])
        let days = try await mirror.snapshot("2027-01-14", "2027-01-17")
        #expect(days.items.map(\.answer) == [.settled, .declined, .settled])
        #expect(Set(days.items.map(\.id)).count == 3)
    }

    @Test("without the login's addresses the mirror's own column answers")
    func answerWithoutAddresses() async throws {
        let mirror = try await CalendarMirrorFixture()
        let calendar = try await mirror.calendar("Personal")
        try await mirror.add("a", Self.hours + ["SUMMARY:Invited", Self.own("NEEDS-ACTION")], to: calendar)
        var query = try mirror.query("2027-01-14", "2027-01-15", await mirror.catalog())
        query.logins[0].addresses = []
        let objects = try await mirror.store.calendarObjects(overlapping: 0..<4_000_000_000)
        let snapshot = try #require(await CalendarExpander().snapshot(of: objects, for: query))
        #expect(try snapshot.item("Invited").answer == .needsAction)
    }

    @Test("tasks: the box, the percentage, and half an hour where there is only one time")
    func tasks() async throws {
        let mirror = try await CalendarMirrorFixture()
        let calendar = try await mirror.calendar("Tasks")
        try await mirror.add(
            "a", ["DUE:20270114T090000Z", "SUMMARY:Order flour", "PERCENT-COMPLETE:40"], to: calendar,
            component: "VTODO")
        try await mirror.add(
            "b", ["DUE;VALUE=DATE:20270114", "SUMMARY:Pay Luke", "STATUS:COMPLETED"], to: calendar, component: "VTODO")
        let day = try await mirror.snapshot("2027-01-14", "2027-01-15")
        let open = try day.item("Order flour (40%)")
        #expect(open.kind == .task(isCompleted: false))
        #expect(open.end.timeIntervalSince(open.start) == 1_800)
        let done = try day.item("Pay Luke")
        #expect(done.kind == .task(isCompleted: true))
        #expect(done.isAllDay)

        let withoutDone = try await mirror.snapshot(
            "2027-01-14", "2027-01-15", options: .init(showsCompletedTasks: false))
        #expect(withoutDone.items.count == 1)
        #expect(try await mirror.snapshot("2027-01-14", "2027-01-15", options: .init(showsTasks: false)).items.isEmpty)
    }

    @Test("declined events are shown unless the setting says no")
    func declinedSetting() async throws {
        let mirror = try await CalendarMirrorFixture()
        let calendar = try await mirror.calendar("Personal")
        try await mirror.add("a", Self.hours + ["SUMMARY:No", Self.own("DECLINED")], to: calendar)
        #expect(try await mirror.snapshot("2027-01-14", "2027-01-15").items.count == 1)
        let hidden = try await mirror.snapshot("2027-01-14", "2027-01-15", options: .init(showsDeclined: false))
        #expect(hidden.items.isEmpty && hidden.entries.isEmpty)
    }

    @Test("the event's colour, else the calendar's, else one from its name")
    func colors() async throws {
        let mirror = try await CalendarMirrorFixture()
        let blue = try await mirror.calendar("Blue", color: "#0000FFFF")
        let plain = try await mirror.calendar("Plain", color: nil, position: 1)
        try await mirror.add("a", Self.hours + ["SUMMARY:Own", "COLOR:Tomato"], to: blue)
        try await mirror.add("b", Self.hours + ["SUMMARY:Calendar"], to: blue)
        try await mirror.add("c", Self.hours + ["SUMMARY:Name"], to: plain)
        let day = try await mirror.snapshot("2027-01-14", "2027-01-15")
        #expect(try day.item("Own").color.hexString == "#ff6347")
        #expect(try day.item("Calendar").color.hexString == "#0000ff")
        #expect(try day.item("Name").color == NCUsernameColor.rgb(for: "Plain"))
    }

    // MARK: Times

    @Test("all-day and floating times are on this Mac's clock, whatever its zone")
    func floatingTimes() async throws {
        let mirror = try await CalendarMirrorFixture()
        let calendar = try await mirror.calendar("Personal")
        try await mirror.add(
            "a", ["DTSTART;VALUE=DATE:20270114", "DTEND;VALUE=DATE:20270115", "SUMMARY:Fair"], to: calendar)
        try await mirror.add("b", ["DTSTART:20270114T100000", "DTEND:20270114T110000", "SUMMARY:Coffee"], to: calendar)
        let objects = try await mirror.store.calendarObjects(overlapping: 0..<4_000_000_000)
        for name in ["Europe/Berlin", "Pacific/Auckland", "America/Los_Angeles"] {
            let grid = try GridFixture(zone: name)
            var query = try mirror.query("2027-01-14", "2027-01-15", await mirror.catalog())
            query.timeZone = grid.calendar.timeZone
            query.interval = DateInterval(start: try grid.date("2027-01-14"), end: try grid.date("2027-01-15"))
            let day = try #require(await CalendarExpander().snapshot(of: objects, for: query))
            #expect(try day.item("Fair").start == grid.date("2027-01-14"), "\(name)")
            #expect(try day.item("Fair").end == grid.date("2027-01-15"), "\(name)")
            #expect(try day.item("Coffee").start == grid.date("2027-01-14 10:00"), "\(name)")
        }
    }

    // MARK: Which events

    @Test("two logins together, without hidden calendars or a login that signed out")
    func twoLogins() async throws {
        let mirror = try await CalendarMirrorFixture(logins: ["lorelai", "rory"])
        let first = try await mirror.calendar("Inn")
        let second = try await mirror.calendar("Yale", login: 1)
        let hidden = try await mirror.calendar("Old", position: 1) { $0.isEnabled = false }
        try await mirror.add("same", Self.hours + ["SUMMARY:At the inn"], to: first)
        try await mirror.add("same", Self.hours + ["SUMMARY:At Yale"], to: second)
        try await mirror.add("old", Self.hours + ["SUMMARY:Hidden"], to: hidden)
        let both = try await mirror.snapshot("2027-01-14", "2027-01-15")
        #expect(Set(both.items.map(\.title)) == ["At the inn", "At Yale"])

        var query = try mirror.query("2027-01-14", "2027-01-15", await mirror.catalog())
        query.logins.removeLast()
        let objects = try await mirror.store.calendarObjects(overlapping: 0..<4_000_000_000)
        let one = try #require(await CalendarExpander().snapshot(of: objects, for: query))
        #expect(one.items.map(\.title) == ["At the inn"])
    }

    @Test("a series that is not complete says so")
    func limits() async throws {
        let mirror = try await CalendarMirrorFixture()
        let calendar = try await mirror.calendar("Personal")
        let rare = try await mirror.add(
            "a", Self.hours + ["SUMMARY:Leap", "RRULE:FREQ=DAILY;RSCALE=CHINESE"], to: calendar)
        let often = try await mirror.add(
            "b", ["DTSTART:20270114T090000Z", "SUMMARY:Tick", "RRULE:FREQ=SECONDLY"], to: calendar)
        try await mirror.add("c", Self.hours + ["SUMMARY:Fine", "RRULE:FREQ=DAILY"], to: calendar)
        let day = try await mirror.snapshot("2027-01-14", "2027-01-15")
        #expect(
            Set(day.notices) == [
                CalendarSeriesNotice(id: rare, title: "Leap", limit: .unsupportedRule),
                CalendarSeriesNotice(id: often, title: "Tick", limit: .cutShort),
            ])
        #expect(try day.item("Leap").id.isEmpty == false)
        #expect(day.entries[try day.item("Leap").id]?.limit == .unsupportedRule)
        #expect(day.entries[try day.item("Fine").id]?.limit == nil)
        #expect(CalendarSeriesNotice.text(for: day.notices)?.contains("2") == true)
        #expect(CalendarSeriesNotice.text(for: []) == nil)
    }

    // MARK: The cache

    @Test("a new colour parses nothing again; a new text and a new zone do")
    func cache() async throws {
        let mirror = try await CalendarMirrorFixture()
        let calendar = try await mirror.calendar("Personal")
        try await mirror.add("a", Self.hours + ["SUMMARY:Before"], to: calendar)
        let expander = CalendarExpander()
        var query = try mirror.query("2027-01-14", "2027-01-15", await mirror.catalog())
        func show() async throws -> CalendarEventsSnapshot {
            let objects = try await mirror.store.calendarObjects(overlapping: 0..<4_000_000_000)
            return try #require(await expander.snapshot(of: objects, for: query))
        }
        _ = try await show()
        try await mirror.calendar("Personal", color: "#FF0000")
        query.logins = await mirror.catalog().logins
        #expect(try await show().item("Before").color.hexString == "#ff0000")
        #expect(await expander.parseCount == 1)

        try await mirror.add("a", Self.hours + ["SUMMARY:After"], to: calendar)
        #expect(try await show().items.map(\.title) == ["After"])
        #expect(await expander.parseCount == 2)

        query.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        _ = try await show()
        #expect(await expander.parseCount == 3)
    }
}

/// Which answer a surface shows while requests overtake each other.
@Suite("Calendar events source")
@MainActor
struct CalendarEventsSourceTests {
    /// Expansions that finish when the test says.
    private actor HeldExpander {
        private var waiting: [Date: CheckedContinuation<Void, Never>] = [:]
        private(set) var started: [Date] = []

        func snapshot(for query: CalendarEventsQuery) async -> CalendarEventsSnapshot? {
            started.append(query.interval.start)
            await withCheckedContinuation { waiting[query.interval.start] = $0 }
            // Deliberately not looking at cancellation: the source has to drop it by itself.
            return CalendarEventsSnapshot(
                notices: [
                    CalendarSeriesNotice(
                        id: Int64(query.interval.start.timeIntervalSince1970), title: "", limit: .cutShort)
                ])
        }

        func finish(_ start: Date) { waiting.removeValue(forKey: start)?.resume() }
    }

    @Test("a slow answer for the last page never replaces the one for this page")
    func staleExpansion() async throws {
        let mirror = try await CalendarMirrorFixture()
        try await mirror.calendar("Personal")
        let catalog = await mirror.catalog()
        let first = try mirror.query("2027-01-11", "2027-01-18", catalog)
        let second = try mirror.query("2027-01-18", "2027-01-25", catalog)
        let held = HeldExpander()
        let source = CalendarEventsSource(store: mirror.store) { _, query in await held.snapshot(for: query) }

        source.show(first)
        #expect(await waitUntilAsync { await held.started == [first.interval.start] })
        source.show(second)
        #expect(await waitUntilAsync { await held.started.count == 2 })

        await held.finish(second.interval.start)
        let shown = Int64(second.interval.start.timeIntervalSince1970)
        #expect(await waitUntil { source.snapshot.notices.map(\.id) == [shown] })
        await held.finish(first.interval.start)
        for _ in 0..<200 { await Task.yield() }
        #expect(source.snapshot.notices.map(\.id) == [shown])
    }

    @Test("events follow the mirror, a hidden calendar and the page")
    func live() async throws {
        let mirror = try await CalendarMirrorFixture()
        let calendar = try await mirror.calendar("Personal")
        let catalog = await mirror.catalog()
        let source = CalendarEventsSource(store: mirror.store, expander: CalendarExpander())
        source.show(try mirror.query("2027-01-14", "2027-01-15", catalog))

        try await mirror.add(
            "a", ["DTSTART:20270114T090000Z", "DTEND:20270114T100000Z", "SUMMARY:New"], to: calendar)
        #expect(await waitUntil { source.snapshot.items.map(\.title) == ["New"] })

        try await mirror.calendar("Personal") { $0.isEnabled = false }
        #expect(await waitUntil { source.snapshot.items.isEmpty })
        try await mirror.calendar("Personal")
        #expect(await waitUntil { catalog.logins.first?.calendars.first?.isShown == true })
        source.show(try mirror.query("2027-01-14", "2027-01-15", catalog))
        #expect(await waitUntil { source.snapshot.items.count == 1 })

        source.stop()
        try await mirror.store.deleteCalendarObjects(hrefs: ["a.ics"], calendarId: calendar)
        for _ in 0..<200 { await Task.yield() }
        #expect(source.snapshot.items.count == 1)
        source.show(try mirror.query("2027-01-14", "2027-01-15", catalog))
        #expect(await waitUntil { source.snapshot.items.isEmpty })
    }

    private func waitUntilAsync(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<5_000 {
            if await condition() { return true }
            await Task.yield()
        }
        return false
    }
}
