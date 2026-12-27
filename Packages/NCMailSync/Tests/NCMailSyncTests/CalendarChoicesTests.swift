// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Testing

@testable import NCMailSync

/// What Settings chooses about calendars: a setting of the Calendar app, the calendar for invitations,
/// and the birthday calendar. Each waits in the login's queue and is sent once.
@Suite("Calendar choices")
struct CalendarChoicesTests {
    private typealias H = CalendarHarness
    private static let config = "/index.php/apps/calendar/v1/config/"

    private struct Fixture {
        let harness: CalendarHarness
        let queue: MutationQueue
        let drainer: OperationDrainer
        let sync: CalendarSync
        let configuration: MutationQueueConfiguration
        var store: MailStore { harness.store }
        var loginId: Int64 { harness.loginId }

        func rows() async throws -> [PendingOperationRecord] { try await store.pendingOperations(loginId: loginId) }
        func calendar(_ suffix: String) async throws -> CalendarRecord? {
            try await store.calendars(loginId: loginId).first { $0.url.hasSuffix(suffix) }
        }
        /// `METHOD path body`, of what was not a read.
        func writes() async -> [(method: String, path: String, body: String)] {
            await harness.transport.requests.compactMap { request in
                guard let method = request.httpMethod, !["PROPFIND", "REPORT", "GET"].contains(method) else {
                    return nil
                }
                return (
                    method, request.url?.path(percentEncoded: true) ?? "",
                    String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                )
            }
        }
        func write(to path: String) async -> [String] { await writes().filter { $0.path == path }.map(\.body) }
    }

    /// A login with the recorded home, mirrored, and a drainer that nothing wakes.
    ///
    /// - Parameter stubs: what has to answer before the defaults do.
    private func fixture(_ stubs: (FakeTransport) async throws -> Void = { _ in }) async throws -> Fixture {
        let harness = try await H()
        try await stubs(harness.transport)
        try await harness.stubDefaults()
        let server = try #require(URL(string: "https://cloud.example.com"))
        let configuration = MutationQueueConfiguration(
            calendar: CalendarWriteSender(store: harness.store, client: harness.base.client),
            calendarSettings: MailClient(
                server: server, credentials: BasicCredentials(loginName: "user", appPassword: "secret"),
                transport: harness.transport, retryPolicy: .none))
        let queue = MutationQueue(store: harness.store, configuration: configuration)
        let loginId = harness.loginId
        let sync = harness.calendarSync(pending: { try await queue.pendingDAVWrites(loginId: loginId) })
        _ = await sync.syncNow()
        return Fixture(
            harness: harness, queue: queue,
            drainer: OperationDrainer(store: harness.store, loginId: loginId, configuration: configuration),
            sync: sync, configuration: configuration)
    }

    private func save(_ fixture: Fixture, _ setting: CalendarSetting, _ value: String) async throws {
        try await fixture.queue.calendar.save(
            setting, value, keeping: ("copy.\(setting.rawValue)", value), loginIds: [fixture.loginId])
    }

    // MARK: Settings of the Calendar app

    @Test func aSettingIsKeptHereAndSentOnceWithItsLastValue() async throws {
        let f = try await fixture { await $0.stub(.method("POST"), with: StubResponse()) }
        for value in ["no", "yes", "no"] { try await save(f, .showWeekends, value) }
        try await save(f, .slotDuration, "00:15:00")
        #expect(try await f.store.metaValue(forKey: "copy.showWeekends") == "no")
        #expect(try await f.rows().count == 4)
        #expect(try await f.queue.pendingDAVWrites(loginId: f.loginId).isEmpty)

        await f.drainer.drain()
        #expect(await f.write(to: Self.config + "showWeekends") == [#"{"value":"no"}"#])
        #expect(await f.write(to: Self.config + "slotDuration") == [#"{"value":"00:15:00"}"#])
        #expect(try await f.rows().isEmpty)
    }

    @Test func offlineASettingWaitsAndIsSentLater() async throws {
        let f = try await fixture {
            await $0.fail(.method("POST"), times: 1, then: StubResponse())
        }
        try await save(f, .showWeekNumbers, "yes")
        await f.drainer.drain()
        #expect(try await f.rows().count == 1)
        #expect(try await f.store.metaValue(forKey: "copy.showWeekNr") == "yes")
        await f.drainer.retryAll()
        #expect(try await f.rows().isEmpty)
        #expect(await f.write(to: Self.config + "showWeekNr").count == 2)
    }

    /// 400 is an app that does not know the setting; 422 one that does not know the value.
    @Test(arguments: [400, 422, 404, 403])
    func aSettingTheServerDoesNotKnowStaysOnThisMac(status: Int) async throws {
        let f = try await fixture { await $0.stub(.method("POST"), with: StubResponse(status: status)) }
        try await save(f, .showDeclined, "no")
        await f.drainer.drain()
        #expect(try await f.rows().isEmpty)
        #expect(try await f.store.metaValue(forKey: "copy.showDeclined") == "no")
        #expect(await f.write(to: Self.config + "showDeclined").count == 1)
    }

    @Test func withoutALoginToTellNothingIsQueued() async throws {
        let f = try await fixture()
        try await f.queue.calendar.save(.showTasks, "no", keeping: ("copy", "no"), loginIds: [])
        #expect(try await f.rows().isEmpty)
        #expect(try await f.store.metaValue(forKey: "copy") == "no")
    }

    @Test func discardingASettingKeepsThisMacsCopy() async throws {
        let f = try await fixture()
        try await save(f, .showTasks, "no")
        await f.drainer.discard(operationId: try #require(try await f.rows().first?.id))
        #expect(try await f.rows().isEmpty)
        #expect(try await f.store.metaValue(forKey: "copy.showTasks") == "no")
    }

    // MARK: The calendar for invitations

    private static let proppatched: @Sendable (FakeTransport) async throws -> Void = {
        await $0.stub(.method("PROPPATCH"), with: try .fixture("dav-calendar-proppatch-ws46.xml", status: 207))
    }

    @Test func invitationsGoToTheLastCalendarChosen() async throws {
        let f = try await fixture(Self.proppatched)
        let personal = try #require(try await f.calendar("/personal/"))
        let scratch = try #require(try await f.calendar("/ncmail-ws49-a/"))
        #expect(personal.isDefaultSchedule)
        try await f.queue.calendar.setDefaultCalendar(try #require(scratch.id))
        #expect(try await f.store.calendars(loginId: f.loginId).filter(\.isDefaultSchedule).map(\.id) == [scratch.id])

        // The server still says the old one, and is not believed while the change waits.
        _ = await f.sync.syncNow()
        #expect(try await f.store.calendars(loginId: f.loginId).filter(\.isDefaultSchedule).map(\.id) == [scratch.id])

        try await f.queue.calendar.setDefaultCalendar(try #require(personal.id))
        try await f.queue.calendar.setDefaultCalendar(try #require(scratch.id))
        await f.drainer.drain()
        let sent = await f.writes()
        #expect(sent.map(\.method) == ["PROPPATCH"])
        // The principal's, not the inbox's.
        #expect(sent.first?.path == "/remote.php/dav/principals/users/user/")
        #expect(
            sent.first?.body.contains(
                "<cal:schedule-default-calendar-URL><d:href>\(H.path)</d:href></cal:schedule-default-calendar-URL>")
                == true)
        #expect(try await f.rows().isEmpty)
    }

    @Test func discardingPutsTheCalendarForInvitationsBack() async throws {
        let f = try await fixture()
        let personal = try #require(try await f.calendar("/personal/")?.id)
        try await f.queue.calendar.setDefaultCalendar(try #require(try await f.calendar("/ncmail-ws49-a/")?.id))
        await f.drainer.discard(operationId: try #require(try await f.rows().first?.id))
        #expect(try await f.rows().isEmpty)
        #expect(try await f.store.calendars(loginId: f.loginId).filter(\.isDefaultSchedule).map(\.id) == [personal])
    }

    @Test func aRefusedOneWaitsForTheUser() async throws {
        let f = try await fixture { await $0.stub(.method("PROPPATCH"), with: StubResponse(status: 403)) }
        let personal = try #require(try await f.calendar("/personal/")?.id)
        try await f.queue.calendar.setDefaultCalendar(try #require(try await f.calendar("/ncmail-ws49-a/")?.id))
        await f.drainer.drain()
        let conflict = try #require(CalendarConflict.all(in: try await f.rows()).first)
        #expect(conflict.reason == .refused)
        try await f.queue.calendar.resolve(conflict.id, loginId: f.loginId, keeping: .mine)
        #expect(try await f.rows().count == 1)
        await f.drainer.drain()
        let again = try #require(CalendarConflict.all(in: try await f.rows()).first)
        try await f.queue.calendar.resolve(again.id, loginId: f.loginId, keeping: .theirs)
        #expect(try await f.rows().isEmpty)
        #expect(try await f.store.calendars(loginId: f.loginId).filter(\.isDefaultSchedule).map(\.id) == [personal])
    }

    @Test func aCalendarMadeOfflineIsThereBeforeItIsChosen() async throws {
        let f = try await fixture {
            try await Self.proppatched($0)
            await $0.stub(.method("MKCOL"), with: StubResponse(status: 201))
        }
        let personal = try #require(try await f.calendar("/personal/")?.id)
        let first = try #require(try await f.calendar("/ncmail-ws49-a/")?.id)
        try await f.queue.calendar.setDefaultCalendar(first)
        let made = try await f.queue.calendar.createCalendar(CalendarChange(name: "Made here"), loginId: f.loginId)
        try await f.queue.calendar.setDefaultCalendar(try #require(made.id))
        await f.drainer.drain()
        #expect(await f.writes().map(\.method) == ["MKCOL", "PROPPATCH"])
        #expect(personal != made.id)
    }

    @Test func onlyAnOwnCalendarForEventsCanBeChosen() async throws {
        let f = try await fixture()
        for suffix in ["/contact_birthdays/", "/ncmail-ws49-sub/"] {
            let id = try #require(try await f.calendar(suffix)?.id)
            await #expect(throws: CalendarWriteError.readOnly) { try await f.queue.calendar.setDefaultCalendar(id) }
        }
        // Choosing the one it is already asks for nothing.
        try await f.queue.calendar.setDefaultCalendar(try #require(try await f.calendar("/personal/")?.id))
        #expect(try await f.rows().isEmpty)
    }

    // MARK: Birthdays

    private static let birthdays = "/remote.php/dav/calendars/user/contact_birthdays/"

    @Test func birthdaysAreSwitchedOffByDeletingTheCalendar() async throws {
        let f = try await fixture { await $0.stub(.method("DELETE"), with: StubResponse(status: 204)) }
        try await f.queue.calendar.setBirthdayCalendar(false, loginId: f.loginId)
        #expect(try await f.calendar("/contact_birthdays/") == nil)
        await f.drainer.drain()
        #expect(await f.writes().map { "\($0.method) \($0.path)" } == ["DELETE \(Self.birthdays)"])
        #expect(try await f.rows().isEmpty)
    }

    @Test func offAndOnAgainBeforeTheServerHeardIsNothing() async throws {
        let f = try await fixture()
        let id = try await f.calendar("/contact_birthdays/")?.id
        try await f.queue.calendar.setBirthdayCalendar(false, loginId: f.loginId)
        try await f.queue.calendar.setBirthdayCalendar(true, loginId: f.loginId)
        #expect(try await f.rows().isEmpty)
        #expect(try await f.calendar("/contact_birthdays/")?.id == id)
    }

    @Test func birthdaysAreSwitchedOnAtOnceAndByTheServerLater() async throws {
        let f = try await fixture {
            await $0.stub(.method("DELETE"), with: StubResponse(status: 204))
            await $0.stub(.method("POST"), with: StubResponse(status: 204))
        }
        try await f.queue.calendar.setBirthdayCalendar(false, loginId: f.loginId)
        await f.drainer.drain()
        #expect(try await f.calendar("/contact_birthdays/") == nil)

        try await f.queue.calendar.setBirthdayCalendar(true, loginId: f.loginId)
        let row = try #require(try await f.calendar("/contact_birthdays/"))
        #expect(!row.isWritable && row.isBirthdays)
        await f.drainer.drain()
        let sent = try #require(await f.writes().last)
        #expect(sent.method == "POST" && sent.path == "/remote.php/dav/calendars/user/")
        #expect(sent.body.contains("<nc:enable-birthday-calendar "))
        #expect(try await f.rows().isEmpty)
        // The server's own description of it lands in the same row.
        _ = await f.sync.syncNow()
        #expect(try await f.calendar("/contact_birthdays/")?.id == row.id)
    }

    /// The changes are folded into the row that switches the calendar on, and have to go with it.
    @Test func whatIsChangedBeforeTheServerHeardIsSentAfterSwitchingOn() async throws {
        let f = try await fixture {
            try await Self.proppatched($0)
            await $0.stub(.method("DELETE"), with: StubResponse(status: 204))
            await $0.stub(.method("POST"), with: StubResponse(status: 204))
        }
        try await f.queue.calendar.setBirthdayCalendar(false, loginId: f.loginId)
        await f.drainer.drain()
        try await f.queue.calendar.setBirthdayCalendar(true, loginId: f.loginId)
        let id = try #require(try await f.calendar("/contact_birthdays/")?.id)
        try await f.queue.calendar.update(calendarId: id, CalendarChange(name: "Cakes", color: "#112233"))
        try await f.queue.calendar.update(calendarId: id, CalendarChange(order: 7, isEnabled: false))
        await f.drainer.drain()
        let sent = await f.writes().dropFirst()
        #expect(sent.map(\.method) == ["POST", "PROPPATCH"])
        let change = try #require(sent.last)
        #expect(change.path == Self.birthdays)
        for value in ["Cakes", "#112233", ">7<", "calendar-enabled"] {
            #expect(change.body.contains(value), "\(value)")
        }
        #expect(try await f.rows().isEmpty)
    }

    @Test func discardingTheSwitchTakesTheCalendarAwayAgain() async throws {
        let f = try await fixture { await $0.stub(.method("DELETE"), with: StubResponse(status: 204)) }
        try await f.queue.calendar.setBirthdayCalendar(false, loginId: f.loginId)
        await f.drainer.drain()
        try await f.queue.calendar.setBirthdayCalendar(true, loginId: f.loginId)
        await f.drainer.discard(operationId: try #require(try await f.rows().first?.id))
        #expect(try await f.rows().isEmpty)
        #expect(try await f.calendar("/contact_birthdays/") == nil)
    }

    @Test func onAndOffAgainBeforeTheServerHeardIsNothing() async throws {
        let f = try await fixture { await $0.stub(.method("DELETE"), with: StubResponse(status: 204)) }
        try await f.queue.calendar.setBirthdayCalendar(false, loginId: f.loginId)
        await f.drainer.drain()
        try await f.queue.calendar.setBirthdayCalendar(true, loginId: f.loginId)
        try await f.queue.calendar.setBirthdayCalendar(false, loginId: f.loginId)
        await f.drainer.drain()
        #expect(await f.writes().map(\.method) == ["DELETE"])
        #expect(try await f.rows().isEmpty)
    }
}
