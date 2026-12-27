// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import Testing

@testable import NextcloudMail

@Suite("Searching the calendar")
@MainActor
struct EventSearchTests {
    private static func at(_ day: String) -> [String] { ["DTSTART:\(day)T090000Z", "DTEND:\(day)T100000Z"] }

    @Test("any word, in the title, place, description, organiser or an attendee")
    func grid() async throws {
        let mirror = try await CalendarMirrorFixture()
        let calendar = try await mirror.calendar("Personal")
        let day = Self.at("20270114")
        for (title, lines) in [
            ("Dragonfly", []), ("Place", ["LOCATION:Café Weston"]), ("Notes", ["DESCRIPTION:Bring the price list"]),
            ("Organiser", ["ORGANIZER;CN=Sookie St. James:mailto:s@inn.example"]),
            ("Guest", ["ORGANIZER:mailto:x@y.example", "ATTENDEE;CN=Luke Danes:mailto:coffee@diner.example"]),
        ] {
            try await mirror.add(title, day + ["SUMMARY:\(title)"] + lines, to: calendar)
        }
        // One date in another room.
        try await mirror.add(
            "series", day + ["SUMMARY:Series", "RRULE:FREQ=DAILY;COUNT=2"], to: calendar,
            others: [Self.at("20270115") + ["RECURRENCE-ID:20270115T090000Z", "SUMMARY:Series", "LOCATION:Attic"]])
        func found(_ text: String) async throws -> [String] {
            try await mirror.snapshot("2027-01-14", "2027-01-16", options: .init(search: CalendarSearchTerms(text)))
                .items.map(\.title).sorted()
        }
        #expect(try await found("onfly") == ["Dragonfly"])
        #expect(try await found("CAFE") == ["Place"])
        #expect(try await found("price") == ["Notes"])
        #expect(try await found("sookie") == ["Organiser"])
        #expect(try await found("inn.example") == ["Organiser"])
        #expect(try await found("danes") == ["Guest"])
        #expect(try await found("coffee@diner") == ["Guest"])
        #expect(try await found("price nowhere dragon") == ["Dragonfly", "Notes"])
        #expect(try await found("attic") == ["Series"])
        #expect(try await found("nowhere").isEmpty)
        #expect(try await found("  ").count == 7)
    }

    @Test("everything on this Mac: what comes next first, then the past, newest first, live")
    func everywhere() async throws {
        let mirror = try await CalendarMirrorFixture()
        let calendar = try await mirror.calendar("Personal")
        try await mirror.add("a", Self.at("20260301") + ["SUMMARY:Fair one"], to: calendar)
        try await mirror.add("b", Self.at("20261201") + ["SUMMARY:Fair two"], to: calendar)
        try await mirror.add("c", Self.at("20310601") + ["SUMMARY:Fair five years on"], to: calendar)
        // Weekly since 2020: its next date, not its first.
        try await mirror.add(
            "d", Self.at("20200102") + ["SUMMARY:Fair committee fair", "LOCATION:Town hall", "RRULE:FREQ=WEEKLY"],
            to: calendar)
        try await mirror.add(
            "e", Self.at("20200102") + ["SUMMARY:Fair songs", "RRULE:FREQ=WEEKLY;UNTIL=20210107T090000Z"], to: calendar)
        try await mirror.add("f", ["SUMMARY:Fair task without a date"], to: calendar, component: "VTODO")
        let catalog = await mirror.catalog()
        let search = EventSearch(store: mirror.store, expander: CalendarExpander())
        func query(_ text: String) throws -> EventSearch.Query {
            EventSearch.Query(
                terms: try #require(CalendarSearchTerms(text)), logins: catalog.logins, zone: mirror.clock.timeZone)
        }
        let clock = mirror.clock
        search.show(try query("fair hall")) { clock.now }
        #expect(await waitUntil { search.hits.count == 5 })
        #expect(
            search.hits.map(\.entry.event.details.title) == [
                "Fair committee fair", "Fair five years on", "Fair two", "Fair one", "Fair songs",
            ])
        #expect(search.hits.map(\.isPast) == [false, false, true, true, true])
        let grid = try GridFixture()
        // Today's, which is not over yet.
        #expect(search.hits.first?.entry.event.start == (try grid.date("2027-01-14 10:00")))
        #expect(search.hits.last?.entry.event.start == (try grid.date("2021-01-07 10:00")))
        // Two of the words beat one.
        #expect(search.best(1).map(\.entry.event.details.title) == ["Fair committee fair"])

        try await mirror.add("g", Self.at("20270115") + ["SUMMARY:Fair news"], to: calendar)
        #expect(await waitUntil { search.hits.dropFirst().first?.entry.event.details.title == "Fair news" })
        search.show(nil) { clock.now }
        #expect(search.hits.isEmpty && search.terms == nil)
    }

    @Test("a result opens its day with the event selected, from the calendar and from mail")
    func reveal() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add("a", Self.at("20280302") + ["SUMMARY:Fair"], to: fixture.calendar)
        let shell = fixture.shell
        let search = shell.makeSearch()
        search.show(
            .init(
                terms: try #require(CalendarSearchTerms("fair")), logins: shell.catalog.logins,
                zone: shell.clock.timeZone)
        ) { shell.clock.now }
        #expect(await waitUntil { search.hits.count == 1 })
        let hit = try #require(search.hits.first)
        let navigation = NavigationState(store: fixture.mirror.store)
        shell.view.searchText = "something else"
        shell.view.show(.week)
        shell.reveal(hit, in: navigation)
        #expect(navigation.isShowingCalendar)
        #expect(shell.view.searchText.isEmpty && shell.view.mode == .week)
        #expect(shell.clock.day(of: shell.view.anchor) == CivilDay(year: 2028, month: 3, day: 2))
        // The grid names the event the same way.
        let objects = try await fixture.mirror.store.calendarObjects(overlapping: 0..<4_000_000_000)
        let day = CalendarEventsQuery(
            interval: DateInterval(start: hit.entry.event.start, duration: 3_600), timeZone: shell.clock.timeZone,
            logins: shell.catalog.logins)
        let drawn = try #require(await CalendarExpander().snapshot(of: objects, for: day))
        #expect(shell.view.selection == .item(try drawn.item("Fair").id))

        shell.search("fair", in: navigation)
        #expect(shell.view.search == CalendarSearchTerms("FAIR"))
    }

    @Test("mail asks for events only while everything is searched, and without a filter")
    func mailTerms() async throws {
        let model = SearchModel(store: try MailStore.inMemory())
        model.text = "fair"
        #expect(model.eventTerms == nil)
        model.scope = .allMail
        #expect(model.eventTerms == CalendarSearchTerms("fair"))
        model.text = "f"
        #expect(model.eventTerms == nil)
        model.text = "fair"
        model.flags.unreadOnly = true
        #expect(model.eventTerms == nil)
    }
}
