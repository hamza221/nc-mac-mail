// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// A calendar for a team that does not come about leaves nothing behind (ADR-0281). The way that works, and a
/// refused share, are in ``TeamsAppLiveTests``.
@Suite("A calendar for a team")
@MainActor
struct TeamCalendarsTests {
    @Test("a server that does not make it in time is told to take it away")
    func slowServer() async throws {
        let f = try await CalendarManagementFixture()
        let calendars = TeamCalendars(center: f.center, store: f.store, patience: .milliseconds(50))
        let before = try await f.store.calendars(loginId: f.login).map(\.id)
        let failure = await calendars.make("Inn", for: "team1", sessionId: f.sessionId, loginId: f.login)
        #expect(failure?.contains("did not make the calendar") == true)
        #expect(try await f.store.calendars(loginId: f.login).map(\.id) == before)
        // The first request may be on its way, so the server is told as well.
        #expect(try await f.rows().last?.kind == OperationKind.calendarCollectionDelete.rawValue)
    }

    @Test("without an engine nothing is made")
    func signedOut() async throws {
        let f = try await CalendarManagementFixture()
        f.shell.management.manager = { _ in nil }
        let calendars = TeamCalendars(center: f.center, store: f.store)
        let failure = await calendars.make("Inn", for: "team1", sessionId: f.sessionId, loginId: f.login)
        #expect(failure == TeamCalendars.offline)
        #expect(try await f.rows().isEmpty)
    }
}
