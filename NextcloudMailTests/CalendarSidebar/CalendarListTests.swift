// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import Testing

@testable import NextcloudMail

/// The calendar list's grouping, and that showing and hiding only goes through the writer.
@Suite("Calendar list")
@MainActor
struct CalendarListTests {
    @Test("by login, then mine, shared, delegated and subscriptions, each in the server's order")
    func sections() async throws {
        let mirror = try await CalendarMirrorFixture(logins: ["lorelai", "rory"])
        try await mirror.calendar("Holidays", position: 0) { $0.sourceURL = "https://example.invalid/a.ics" }
        try await mirror.calendar("Kitchen", position: 1) {
            $0.sharedBy = "/remote.php/dav/principals/users/sookie/"
            $0.ownerName = "Sookie"
        }
        try await mirror.calendar("Zebra", position: 2)
        try await mirror.calendar("Desk", position: 3) {
            $0.delegatorURL = "/remote.php/dav/principals/users/michel%20g/"
            // Also a shared one of Michel's: the delegation is what brought it here.
            $0.sharedBy = "/remote.php/dav/principals/users/sookie/"
        }
        try await mirror.calendar("Apple", position: 4)
        try await mirror.calendar("Classes", login: 1)

        let sections = CalendarListSections(await mirror.catalog().logins).sections
        #expect(sections.map(\.id.group) == [.own, .shared, .delegated("michel g"), .subscription, .own])
        #expect(sections.map(\.login) == ["lorelai", "lorelai", "lorelai", "lorelai", "rory"])
        #expect(sections[0].calendars.map(\.name) == ["Zebra", "Apple"])
        #expect(sections[1].calendars.first?.ownerName == "Sookie")
        #expect(sections[4].calendars.map(\.name) == ["Classes"])
    }

    @Test("one login is not named; two with one name are told apart by their server")
    func loginNames() async throws {
        let one = try await CalendarMirrorFixture()
        try await one.calendar("Personal")
        #expect(CalendarListSections(await one.catalog().logins).sections.map(\.login) == [nil])

        let two = try await CalendarMirrorFixture(logins: ["lorelai", "lorelai"])
        try await two.calendar("Personal")
        try await two.calendar("Personal", login: 1)
        #expect(
            CalendarListSections(await two.catalog().logins).sections.map(\.login)
                == ["lorelai@cloud0.example.invalid", "lorelai@cloud1.example.invalid"])
    }

    @Test("the catalog follows sign-in, sign-out and an empty login")
    func catalog() async throws {
        let mirror = try await CalendarMirrorFixture(logins: ["lorelai", "rory"])
        let catalog = CalendarCatalog(store: mirror.store)
        #expect(!catalog.isLoaded && !catalog.hasCalendars)
        let sessions = mirror.logins.map { (id: $0.sessionId, identity: $0.identity) }
        catalog.watch([sessions[0]])
        #expect(await waitUntil { catalog.isLoaded })
        #expect(!catalog.hasCalendars)

        try await mirror.calendar("Yale", login: 1)
        catalog.watch(sessions)
        #expect(!catalog.isLoaded)
        #expect(await waitUntil { catalog.isLoaded && catalog.hasCalendars })
        // The rows stay in the mirror; the session does not.
        catalog.watch([sessions[0]])
        #expect(!catalog.hasCalendars && catalog.isLoaded)
    }

    @Test("a sync that only moved its bookkeeping changes nothing on screen")
    func bookkeeping() async throws {
        let mirror = try await CalendarMirrorFixture()
        let id = try await mirror.calendar("Personal")
        let before = await mirror.catalog().logins
        try await mirror.store.setCalendarSyncToken("token", lastSyncAt: 5, calendarId: id)
        #expect(await mirror.catalog().logins == before)
    }
}

/// Stands in for the queued write of WS-50.
actor RecordingVisibilityWriter: CalendarVisibilityWriting {
    struct Refused: Error {}

    private let store: MailStore
    private let isRefusing: Bool
    private(set) var written: [(name: String, isShown: Bool, sessionId: String)] = []

    init(store: MailStore, isRefusing: Bool = false) {
        self.store = store
        self.isRefusing = isRefusing
    }

    func setShown(_ isShown: Bool, calendar: CalendarInfo, sessionId: String) async throws {
        written.append((calendar.name, isShown, sessionId))
        if isRefusing { throw Refused() }
        guard var row = try await store.calendars(loginId: calendar.loginId).first(where: { $0.id == calendar.id })
        else { return }
        row.isEnabled = isShown
        try await store.upsert(calendar: row)
    }
}
