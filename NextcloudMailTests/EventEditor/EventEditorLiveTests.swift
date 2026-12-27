// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import NextcloudUI
import Testing

@testable import NextcloudMail

/// The editor against a real server, off unless asked for. It makes one calendar and a few events, and
/// takes them away again, out of the trash bin too:
///
/// ```
/// TEST_RUNNER_NCMAIL_LIVE_EDITOR=http://nextcloud.local TEST_RUNNER_NCMAIL_LIVE_USER=admin \
///   TEST_RUNNER_NCMAIL_LIVE_PASSWORD=admin \
///   xcodebuild … test -only-testing:NextcloudMailTests/EventEditorLiveTests
/// ```
@Suite(
    "Event editor against a live server", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCMAIL_LIVE_EDITOR"] != nil))
@MainActor
struct EventEditorLiveTests {
    @MainActor
    private struct Live {
        let dav: DAVClient
        let store: MailStore
        let sync: CalendarSync
        let services: EventEditorServices
        let drainer: OperationDrainer
        let loginId: Int64
        let personal: Int64
        let other: Int64
        let home: URL
        let otherURL: URL

        /// What the queue sent, read back from the server itself.
        func onServer(_ title: String, in calendar: Int64) async throws -> [ICalendar] {
            let row = try #require(try await store.calendars(loginId: loginId).first { $0.id == calendar })
            let folder = dav.resolve(href: row.url)
            let hrefs = try await objects(title, in: calendar).map(\.href)
            return try await dav.calendarMultiget(folder, hrefs: hrefs).compactMap(\.calendarData)
                .map(ICalendar.parse)
        }

        func objects(_ title: String, in calendar: Int64) async throws -> [CalendarObjectRecord] {
            try await store.calendarObjects(overlapping: 0..<4_000_000_000)
                .filter { $0.calendarId == calendar && $0.summary?.hasPrefix(title) == true }
        }

        func save(_ model: EventEditorModel, _ scope: ICalScope = .occurrence) async throws {
            await model.save(scope)
            #expect(model.failure == nil && model.question == nil && model.conflict == nil)
            await drainer.drain()
            #expect(try await store.pendingOperations(loginId: loginId).isEmpty)
        }

        func open(_ record: CalendarObjectRecord, _ slot: String) async throws -> EventEditorModel {
            try #require(
                try await EventEditorModel.existing(
                    objectId: record.id, recurrenceID: ICalRecurrenceID(rawValue: slot), services: services))
        }
    }

    private static let prefix = "ncmail-ws53-"

    private func live() async throws -> Live {
        let environment = ProcessInfo.processInfo.environment
        let server = try #require(environment["NCMAIL_LIVE_EDITOR"].flatMap(URL.init(string:)))
        let name = try #require(environment["NCMAIL_LIVE_USER"])
        let password = try #require(environment["NCMAIL_LIVE_PASSWORD"])
        let store = try MailStore.inMemory()
        let credentials = BasicCredentials(loginName: name, appPassword: password)
        let dav = DAVClient(server: server, credentials: credentials)
        let identity = ServerIdentity(serverURL: server, loginName: name)
        let loginId = try #require(try await store.ensureLogin(identity).id)
        let home = server.appending(path: "remote.php/dav/calendars/\(name)", directoryHint: .isDirectory)
        let other = home.appending(
            path: Self.prefix + UUID().uuidString.prefix(8).lowercased(), directoryHint: .isDirectory)
        try await dav.createCalendar(other, name: "WS-53 scratch", color: "#0082C9", components: ["VEVENT"])
        let sync = CalendarSync(
            store: store, client: dav, loginId: loginId, pendingWrites: { [] }, snapshot: { nil })
        _ = try #require(await sync.syncNow())
        let configuration = MutationQueueConfiguration(calendar: CalendarWriteSender(store: store, client: dav))
        let queue = MutationQueue(store: store, configuration: configuration)
        let shell = CalendarShell(store: store, clock: try CalendarMirrorFixture.clock(at: "2027-01-14 10:40"))
        shell.catalog.watch([(AccountSession.identifier(server: identity.serverURL, loginName: name), identity)])
        #expect(
            await waitUntil {
                shell.catalog.logins.first.map { !$0.calendars.isEmpty && !$0.addresses.isEmpty } ?? false
            })
        var services = EventEditorServices(
            store: store, clock: shell.clock, logins: { shell.catalog.logins }, writer: { _ in queue.calendar })
        let files = FilesListingSync(
            store: store, dav: dav, client: MailClient(server: server, credentials: credentials), loginId: loginId)
        services.files = { _ in files }
        let calendars = try await store.calendars(loginId: loginId)
        return Live(
            dav: dav, store: store, sync: sync, services: services,
            drainer: OperationDrainer(store: store, loginId: loginId, configuration: configuration), loginId: loginId,
            personal: try #require(calendars.first { $0.url.hasSuffix("/personal/") }?.id),
            other: try #require(calendars.first { $0.url.contains(other.lastPathComponent) }?.id), home: home,
            otherURL: other)
    }

    private func cleanUp(_ live: Live, title: String) async throws {
        for calendar in [live.personal, live.other] {
            for object in try await live.objects(title, in: calendar) {
                let row = try #require(
                    try await live.store.calendars(loginId: live.loginId).first { $0.id == calendar })
                let url =
                    object.href.contains("/")
                    ? live.dav.resolve(href: object.href) : live.dav.resolve(href: row.url).appending(path: object.href)
                try? await live.dav.delete(url)
            }
        }
        try? await live.dav.delete(live.otherURL, permanently: true)
        let bin = try #require(try await live.dav.calendarHome(live.home).trashBin)
        for object in try await live.dav.trashedObjects(in: bin) where object.calendarData.contains("SUMMARY:\(title)")
        {
            try await live.dav.delete(object.url)
        }
        #expect(
            try await !live.dav.trashedObjects(in: bin).contains { $0.calendarData.contains("SUMMARY:\(title)") })
    }

    @Test("create, every scope, move, a file, and delete")
    func everything() async throws {
        let live = try await live()
        let title = Self.prefix + UUID().uuidString.prefix(8).lowercased()
        do { try await run(live, title) } catch {
            try await cleanUp(live, title: title)
            throw error
        }
        try await cleanUp(live, title: title)
    }

    private func run(_ live: Live, _ title: String) async throws {
        // A series in a zone that is neither the user's nor the server's.
        let new = try #require(
            try await EventEditorModel.new(
                EventSeed(start: try GridFixture().date("2027-01-14 10:00"), title: title, calendarId: live.personal),
                day: live.services.clock.today, services: live.services))
        new.changeTimes {
            $0.setStartZone(.named("America/New_York"))
            $0.setEndZone(.named("America/New_York"))
        }
        new.draft.repetition.setFrequency(.daily, times: new.draft.times)
        new.draft.repetition.change { $0.end = .after(6) }
        try await live.save(new)
        var sent = try #require(try await live.onServer(title, in: live.personal).first)
        #expect(sent.events.first?.component.property("DTSTART")?.rawValue == "20270114T100000")
        #expect(sent.events.first?.recurrenceRule == "FREQ=DAILY;COUNT=6")
        let zone = try #require(sent.root.components.first { $0.name == "VTIMEZONE" })
        #expect(zone.property("TZID")?.rawValue == "America/New_York")
        #expect(Set(zone.components.map(\.name)) == ["STANDARD", "DAYLIGHT"])

        // 10:00 in New York is 15:00 in GMT.
        func record() async throws -> CalendarObjectRecord {
            try #require(try await live.objects(title, in: live.personal).first { $0.summary == title })
        }
        let once = try await live.open(try await record(), "20270115T150000Z")
        once.draft.location = "Kitchen"
        try await live.save(once, .occurrence)
        sent = try #require(try await live.onServer(title, in: live.personal).first)
        #expect(sent.events.compactMap { $0.component.text("LOCATION") } == ["Kitchen"])
        #expect(sent.events.count == 2)

        let all = try await live.open(try await record(), "20270116T150000Z")
        all.draft.notes = "For everyone"
        try await live.save(all, .series)
        sent = try #require(try await live.onServer(title, in: live.personal).first)
        #expect(sent.events.first?.component.text("DESCRIPTION") == "For everyone")

        let later = try await live.open(try await record(), "20270118T150000Z")
        later.draft.title = title + "-later"
        try await live.save(later, .future)
        let both = try await live.onServer(title, in: live.personal)
        #expect(both.count == 2)
        #expect(both.contains { $0.events.first?.recurrenceRule?.contains("UNTIL") == true })
        #expect(both.contains { $0.events.first?.recurrenceRule == "FREQ=DAILY;COUNT=2" })

        // One of this Mac's files, on an event that then goes to another calendar.
        let single = try #require(
            try await EventEditorModel.new(
                EventSeed(
                    start: try GridFixture().date("2027-02-01 10:00"), title: title + "-single",
                    calendarId: live.personal), day: live.services.clock.today, services: live.services))
        let file = FileManager.default.temporaryDirectory.appending(path: "\(title).txt")
        try Data("menu".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        await single.upload([file])
        #expect(single.failure == nil)
        let path = try #require(single.draft.attachments.first?.path)
        try await live.save(single)
        let held = try #require(try await live.onServer(title + "-single", in: live.personal).first)
        #expect(held.events.first?.component.property("ATTACH")?.rawValue.contains("/f/") == true)

        let row = try #require(try await live.objects(title + "-single", in: live.personal).first)
        let moving = try await live.open(row, "20270201T090000Z")
        moving.setCalendar(live.other)
        try await live.save(moving, moving.scopes.first ?? .occurrence)
        #expect(try await live.onServer(title + "-single", in: live.other).count == 1)

        let moved = try #require(try await live.objects(title + "-single", in: live.other).first)
        let doomed = try await live.open(moved, "20270201T090000Z")
        await doomed.delete(doomed.deletionScopes.first ?? .occurrence)
        #expect(doomed.failure == nil)
        await live.drainer.drain()
        #expect(
            try await live.dav.calendarMultiget(live.otherURL, hrefs: [moved.href]).allSatisfy {
                $0.calendarData == nil
            })

        let user = live.home.lastPathComponent
        let stored = live.home.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "files/\(user)").appending(path: path)
        try await live.dav.delete(stored)
    }
}
