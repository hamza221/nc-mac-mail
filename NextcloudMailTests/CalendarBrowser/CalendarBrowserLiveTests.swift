// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// Drags against a real server: what the grid's changes become there, and a conflict that a second
/// client really made. Off by default.
///
/// Everything goes into the user's `personal` calendar under names starting with `ncmail-ws52-`. The
/// test leaves the objects for whoever runs it to delete for good, because the app has no way around
/// the trash bin. The attendee has to be a user of that server.
///
/// ```
/// TEST_RUNNER_NCMAIL_LIVE_BROWSER=http://nextcloud.local TEST_RUNNER_NCMAIL_LIVE_USER=admin \
///   TEST_RUNNER_NCMAIL_LIVE_PASSWORD=admin TEST_RUNNER_NCMAIL_LIVE_ATTENDEE=alice@example.net \
///   xcodebuild … test -only-testing:NextcloudMailTests/CalendarBrowserLiveTests
/// ```
@Suite(
    "Calendar browser against a live server", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCMAIL_LIVE_BROWSER"] != nil))
@MainActor
struct CalendarBrowserLiveTests {
    private struct Live {
        let client: DAVClient
        let store: MailStore
        let shell: CalendarShell
        let writer: CalendarWriter
        let drainer: OperationDrainer
        let loginId: Int64
        let personal: Int64
        let own: String

        func object(_ uid: String) async throws -> CalendarObjectRecord {
            try #require(try await store.calendarObjects(uid: uid, loginId: loginId).first)
        }

        /// What the server has under the name the mirror knows it by.
        func onServer(_ uid: String) async throws -> (calendar: ICalendar, etag: String?) {
            let href = try await object(uid).href
            let folder = client.resolve(href: href).deletingLastPathComponent()
            let found = try await client.calendarMultiget(folder, hrefs: [href]).first { $0.calendarData != nil }
            return (try ICalendar.parse(try #require(found?.calendarData)), found?.etag)
        }

        func times(_ uid: String, at index: Int = 0) async throws -> [String] {
            let calendar = try await onServer(uid).calendar
            let events = calendar.root.components.filter { $0.name == "VEVENT" }
            guard events.indices.contains(index) else { return [] }
            return ["DTSTART", "DTEND"].compactMap { events[index].property($0)?.rawValue }
        }

        /// The other client.
        func editOnServer(_ uid: String, _ old: String, _ new: String) async throws {
            let held = try await onServer(uid)
            let text = String(decoding: held.calendar.serialize(), as: UTF8.self).replacingOccurrences(
                of: old, with: new)
            _ = try await client.put(
                client.resolve(href: try await object(uid).href), data: Data(text.utf8),
                contentType: "text/calendar; charset=utf-8", ifMatch: held.etag, createOnly: false)
        }
    }

    private func live() async throws -> Live {
        let environment = ProcessInfo.processInfo.environment
        let server = try #require(environment["NCMAIL_LIVE_BROWSER"].flatMap(URL.init(string:)))
        let name = try #require(environment["NCMAIL_LIVE_USER"])
        let password = try #require(environment["NCMAIL_LIVE_PASSWORD"])
        let store = try MailStore.inMemory()
        let client = DAVClient(server: server, credentials: BasicCredentials(loginName: name, appPassword: password))
        let identity = ServerIdentity(serverURL: server, loginName: name)
        let loginId = try #require(try await store.ensureLogin(identity).id)
        let sync = CalendarSync(
            store: store, client: client, loginId: loginId, pendingWrites: { [] }, snapshot: { nil })
        _ = try #require(await sync.syncNow())
        let configuration = MutationQueueConfiguration(calendar: CalendarWriteSender(store: store, client: client))
        let queue = MutationQueue(store: store, configuration: configuration)
        let shell = CalendarShell(store: store, clock: try CalendarMirrorFixture.clock(at: "2027-01-14 10:40"))
        shell.writer = { _ in queue.calendar }
        shell.catalog.watch([(AccountSession.identifier(server: identity.serverURL, loginName: name), identity)])
        #expect(
            await waitUntil {
                shell.catalog.logins.first.map { !$0.calendars.isEmpty && !$0.addresses.isEmpty } ?? false
            })
        let personal = try #require(
            try await store.calendars(loginId: loginId).first { $0.url.hasSuffix("/personal/") }?.id)
        return Live(
            client: client, store: store, shell: shell, writer: queue.calendar,
            drainer: OperationDrainer(store: store, loginId: loginId, configuration: configuration), loginId: loginId,
            personal: personal, own: try #require(shell.catalog.logins.first?.addresses.sorted().first))
    }

    private func create(_ live: Live, _ name: String, _ lines: [String]) async throws -> String {
        let uid = "ncmail-ws52-\(name)-\(UUID().uuidString.prefix(8).lowercased())"
        let text =
            [
                "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//ncmail ws52//EN", "BEGIN:VEVENT", "UID:\(uid)",
                "DTSTAMP:20261224T100000Z", "DTSTART:20270114T090000Z", "DTEND:20270114T100000Z", "SUMMARY:\(uid)",
            ]
            + lines + ["END:VEVENT", "END:VCALENDAR", ""]
        try await live.writer.create(try ICalendar.parse(text.joined(separator: "\r\n")), in: live.personal)
        await live.drainer.drain()
        return uid
    }

    private func drag(
        _ live: Live, _ uid: String, from start: String, to range: CalendarGridRange, isResize: Bool = false,
        _ scope: ICalScope? = nil, in changes: CalendarChanges
    ) async throws {
        let grid = try GridFixture()
        let query = CalendarEventsQuery(
            interval: DateInterval(start: try grid.date("2027-01-01"), end: try grid.date("2027-03-01")),
            timeZone: live.shell.clock.timeZone, logins: live.shell.catalog.logins)
        let objects = try await live.store.calendarObjects(overlapping: 0..<4_000_000_000)
        let snapshot = try #require(await CalendarExpander().snapshot(of: objects, for: query))
        let date = try grid.date(start)
        let item = try #require(snapshot.items.first { $0.title == uid && $0.start == date }, "nothing at \(start)")
        #expect(item.canMove)
        await changes.change(try #require(snapshot.entries[item.id]), item: item, to: range, isResize: isResize)
        if let scope { await changes.answer(try #require(changes.question), scope) }
        #expect(changes.question == nil && changes.failure == nil)
        await live.drainer.drain()
        #expect(try await live.store.pendingOperations(loginId: live.loginId).allSatisfy { $0.lastError == "conflict" })
    }

    @Test("move, resize, this and future, undo, and a conflict decided both ways")
    func everything() async throws {
        let live = try await live()
        let grid = try GridFixture()
        let changes = CalendarChanges(shell: live.shell, isBesideMail: false)

        // Move and resize, then back.
        let single = try await create(live, "single", [])
        try await drag(
            live, single, from: "2027-01-14 10:00", to: try grid.range("2027-01-15 12:00", "2027-01-15 13:00"),
            in: changes)
        #expect(try await live.times(single) == ["20270115T110000Z", "20270115T120000Z"])
        try await drag(
            live, single, from: "2027-01-15 12:00", to: try grid.range("2027-01-15 12:00", "2027-01-15 14:30"),
            isResize: true, in: changes)
        #expect(try await live.times(single) == ["20270115T110000Z", "20270115T133000Z"])
        live.shell.history.undo()
        #expect(await eventually { try await !live.store.pendingOperations(loginId: live.loginId).isEmpty })
        await live.drainer.drain()
        #expect(try await live.times(single) == ["20270115T110000Z", "20270115T120000Z"])

        // One date of a meeting, and then it and all later ones.
        let attendee = try #require(ProcessInfo.processInfo.environment["NCMAIL_LIVE_ATTENDEE"])
        let series = try await create(
            live, "series",
            [
                "RRULE:FREQ=WEEKLY;COUNT=4;BYDAY=TH", "ORGANIZER:mailto:\(live.own)",
                "ATTENDEE;PARTSTAT=ACCEPTED:mailto:\(live.own)", "ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:\(attendee)",
            ])
        try await drag(
            live, series, from: "2027-01-21 10:00", to: try grid.range("2027-01-21 15:00", "2027-01-21 16:00"),
            .occurrence, in: changes)
        #expect(changes.notice?.isEmailed == true)
        #expect(try await live.times(series, at: 1) == ["20270121T140000Z", "20270121T150000Z"])
        try await drag(
            live, series, from: "2027-01-28 10:00", to: try grid.range("2027-01-29 10:00", "2027-01-29 11:00"),
            .future, in: changes)
        let old = try await live.onServer(series).calendar
        #expect(old.events.first?.recurrenceRule?.contains("UNTIL=20270128T085959Z") == true)
        let related = try #require(old.events.first?.component.property("RELATED-TO")?.rawValue)
        let new = try await live.onServer(related).calendar
        #expect(new.events.first?.recurrenceRule == "FREQ=WEEKLY;COUNT=2;BYDAY=FR")
        #expect(try await live.times(related) == ["20270129T090000Z", "20270129T100000Z"])

        // Somebody moves it first.
        let conflicts = live.shell.conflicts
        for choice in [CalendarConflict.Choice.mine, .theirs] {
            let uid = try await create(live, "conflict", [])
            try await live.editOnServer(uid, "DTSTART:20270114T090000Z", "DTSTART:20270114T080000Z")
            try await drag(
                live, uid, from: "2027-01-14 10:00", to: try grid.range("2027-01-14 14:00", "2027-01-14 15:00"),
                in: changes)
            #expect(await waitUntil { conflicts.items.count == 1 })
            let item = try #require(conflicts.items.first)
            let versions = CalendarConflictVersions(item.conflict, zone: live.shell.clock.timeZone)
            #expect(versions.mine?.range == (try grid.range("2027-01-14 14:00", "2027-01-14 15:00")))
            #expect(versions.theirs?.range == (try grid.range("2027-01-14 09:00", "2027-01-14 11:00")))
            try await conflicts.resolve(item, keeping: choice)
            await live.drainer.drain()
            #expect(await waitUntil { conflicts.items.isEmpty })
            #expect(
                try await live.times(uid)
                    == (choice == .mine
                        ? ["20270114T130000Z", "20270114T140000Z"] : ["20270114T080000Z", "20270114T100000Z"]))
        }
    }
}
