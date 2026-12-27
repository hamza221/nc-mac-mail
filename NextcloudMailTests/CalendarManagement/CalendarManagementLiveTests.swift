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

/// Calendar management against a real server, off unless asked for. It makes one calendar, shares it
/// with `alice`, and takes everything away again, out of the trash bin too:
///
/// ```
/// TEST_RUNNER_NCMAIL_LIVE_MANAGEMENT=http://nextcloud.local TEST_RUNNER_NCMAIL_LIVE_USER=admin \
///   TEST_RUNNER_NCMAIL_LIVE_PASSWORD=admin \
///   xcodebuild … test -only-testing:NextcloudMailTests/CalendarManagementLiveTests
/// ```
@Suite(
    "Calendar management against a live server", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCMAIL_LIVE_MANAGEMENT"] != nil))
@MainActor
struct CalendarManagementLiveTests {
    private static let prefix = "ncmail-ws55-"

    /// One signed-in user, with everything the app gives one.
    @MainActor
    private struct Live {
        let dav: DAVClient
        let store: MailStore
        let sync: CalendarSync
        let shell: CalendarShell
        let drainer: OperationDrainer
        let home: URL
        let loginId: Int64

        var center: CalendarManagementCenter { shell.management }
        var login: CalendarLogin { get throws { try #require(shell.catalog.logins.first) } }

        init(_ server: URL, _ name: String, _ password: String) async throws {
            let store = try MailStore.inMemory()
            let credentials = BasicCredentials(loginName: name, appPassword: password)
            let dav = DAVClient(server: server, credentials: credentials)
            let identity = ServerIdentity(serverURL: server, loginName: name)
            let loginId = try #require(try await store.ensureLogin(identity).id)
            // The account sync asks for this in the app.
            try await store.save(
                serverSnapshot: ServerSnapshotRecord(
                    loginId: loginId, serverVersion: "36.0.0", apps: ["calendar"], checkedAt: 1))
            let sync = CalendarSync(
                store: store, client: dav, loginId: loginId, pendingWrites: { [] }, snapshot: { nil })
            let configuration = MutationQueueConfiguration(calendar: CalendarWriteSender(store: store, client: dav))
            let queue = MutationQueue(store: store, configuration: configuration)
            let shell = CalendarShell(store: store, clock: try CalendarMirrorFixture.clock(at: "2027-01-14 10:40"))
            shell.catalog.watch([(AccountSession.identifier(server: identity.serverURL, loginName: name), identity)])
            shell.writer = { _ in queue.calendar }
            let manager = CalendarManager(
                store: store, dav: dav, client: MailClient(server: server, credentials: credentials),
                loginId: loginId, refresh: {})
            shell.management.manager = { _ in manager }
            self.dav = dav
            self.store = store
            self.sync = sync
            self.shell = shell
            self.loginId = loginId
            drainer = OperationDrainer(store: store, loginId: loginId, configuration: configuration)
            home = server.appending(path: "remote.php/dav/calendars/\(name)", directoryHint: .isDirectory)
            _ = try #require(await sync.syncNow())
            #expect(await waitUntil { shell.catalog.logins.first?.calendars.isEmpty == false })
        }

        func send() async throws {
            await drainer.drain()
            #expect(try await store.pendingOperations(loginId: loginId).isEmpty)
        }

        func info(_ name: String) throws -> CalendarInfo {
            try #require(try login.calendars.first { $0.name.hasPrefix(name) })
        }

        func onServer(_ name: String) async throws -> RemoteCalendar? {
            try await dav.calendarHome(home).calendars.first { $0.displayName?.hasPrefix(name) == true }
        }
    }

    @Test("make, change, share, publish, restore from the bin, export, leave and delete")
    func everything() async throws {
        let environment = ProcessInfo.processInfo.environment
        let server = try #require(environment["NCMAIL_LIVE_MANAGEMENT"].flatMap(URL.init(string:)))
        let admin = try await Live(
            server, try #require(environment["NCMAIL_LIVE_USER"]), try #require(environment["NCMAIL_LIVE_PASSWORD"]))
        let alice = try await Live(server, "alice", "alice")
        // A server makes ten calendars an hour for a user, so what a failed run left is used again.
        let left = try await admin.onServer(Self.prefix)?.displayName?.split(separator: " ").first
        let name = left.map(String.init) ?? Self.prefix + UUID().uuidString.prefix(8).lowercased()
        try await run(admin, alice, name)
        try await cleanUp(admin, name)
    }

    private func cleanUp(_ admin: Live, _ name: String) async throws {
        if let calendar = try await admin.onServer(name) { try await admin.dav.delete(calendar.url) }
        let model = CalendarTrashModel(login: try admin.login.id, center: admin.center)
        await model.refresh()
        let row = try #require(
            try await admin.store.serverResult(
                kind: CalendarManagementRow.trash, key: CalendarManagementRow.onlyKey, loginId: admin.loginId))
        let mine = try #require(row.answer(as: CalendarTrash.self)).items.filter { $0.title?.hasPrefix(name) == true }
        #expect(!mine.isEmpty)
        for item in mine {
            let line = CalendarTrashModel.Line(item: item, calendar: nil)
            await model.confirm(.delete(line))
        }
        #expect(model.phase == .answered)
        let left = try #require(
            try await admin.store.serverResult(
                kind: CalendarManagementRow.trash, key: CalendarManagementRow.onlyKey, loginId: admin.loginId))
        let remaining = try #require(left.answer(as: CalendarTrash.self))
        #expect(!remaining.items.contains { $0.title?.hasPrefix(name) == true })
    }

    private func run(_ admin: Live, _ alice: Live, _ name: String) async throws {
        // Make, rename, recolour.
        if try await admin.onServer(name) == nil {
            let new = CalendarFormModel(login: try admin.login.id, center: admin.center)
            new.name = name
            new.holdsTasks = true
            #expect(await new.save())
            try await admin.send()
        }
        let made = try #require(try await admin.onServer(name))
        #expect(made.components == ["VEVENT", "VTODO"])
        _ = await admin.sync.syncNow()
        #expect(await waitUntil { (try? admin.info(name)) != nil })
        let id = try admin.info(name).id
        let record = try #require(try await admin.store.calendar(id: id))
        let session = try admin.login.id
        let edit = try #require(CalendarFormModel(record, sessionId: session, center: admin.center))
        #expect(edit.name.hasPrefix(name))
        edit.name = name + " \(Int(Date.now.timeIntervalSince1970))"
        edit.pick(try #require(NCRGB(hex: "9750A4")))
        edit.isTransparent = true
        #expect(await edit.save())
        try await admin.send()
        let changed = try #require(try await admin.onServer(name))
        #expect(changed.displayName == edit.name)
        #expect(changed.color?.uppercased().hasPrefix("#9750A4") == true)
        #expect(changed.isTransparent == true)

        // Share: read, then edit, then not any more.
        let sharing = CalendarSharingModel(try admin.info(name), login: try admin.login, center: admin.center)
        let watching = Task { await sharing.observe() }
        defer { watching.cancel() }
        #expect(await waitUntil { sharing.record != nil })
        let search = sharing.search
        search.term = "alice"
        await search.search()
        #expect(await waitUntil { search.results(except: []).contains { $0.principal.hasSuffix("/alice") } })
        let person = try #require(search.results(except: []).first { $0.principal.hasSuffix("/users/alice") })
        await sharing.share(with: person)
        #expect(sharing.failure == nil)
        #expect(await waitUntil { sharing.shares.map(\.canWrite) == [false] })
        #expect(try await alice.onServer(name)?.canWrite == false)
        await sharing.setCanWrite(try #require(sharing.shares.first), true)
        #expect(await waitUntil { sharing.shares.map(\.canWrite) == [true] })
        #expect(try await alice.onServer(name)?.canWrite == true)
        await sharing.remove(try #require(sharing.shares.first))
        #expect(await waitUntil { sharing.shares.isEmpty })
        #expect(try await alice.onServer(name) == nil)

        // Publish. Anybody can read the feed, until nobody can.
        await sharing.publish()
        #expect(await waitUntil { sharing.links.subscription != nil && sharing.links.page != nil })
        let feed = try #require(sharing.links.subscription)
        func status(_ url: URL) async throws -> Int {
            try await URLSessionTransport().send(URLRequest(url: url)).1.statusCode
        }
        #expect(try await status(feed) == 200)
        let page = try #require(sharing.links.page)
        #expect(try await status(page) == 200)
        await sharing.unpublish()
        #expect(await waitUntil { sharing.links.publicLink == nil })
        #expect(try await status(feed) == 404)

        // An event from a file, exported again, deleted, and back from the bin.
        let file = FileManager.default.temporaryDirectory.appending(path: "\(name).ics")
        defer { try? FileManager.default.removeItem(at: file) }
        let lines = [
            "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//ncmail//ws55//EN", "BEGIN:VEVENT", "UID:\(name)",
            "DTSTAMP:20270101T000000Z", "DTSTART:20270114T090000Z", "DTEND:20270114T100000Z",
            "SUMMARY:\(name) event", "END:VEVENT", "END:VCALENDAR", "",
        ]
        try Data(lines.joined(separator: "\r\n").utf8).write(to: file)
        func events() async throws -> [CalendarObjectRecord] { try await admin.store.calendarObjects(calendarId: id) }
        // A calendar left by a failed run may have it already.
        if try await events().isEmpty {
            let intake = CalendarImportModel(
                .init(url: file, isTemporary: false, calendarId: id), shell: admin.shell, store: admin.store)
            await intake.load()
            #expect(intake.target?.id == id)
            intake.start()
            await intake.finish()
            #expect(intake.phase == .finished(imported: 1, failed: 0))
            try await admin.send()
        }
        _ = await admin.sync.syncNow()
        await admin.center.export(try admin.info(name), color: nil, to: file)
        #expect(admin.center.failure == nil)
        #expect(try CalendarFile(Data(contentsOf: file), timeZone: .gmt).items.map(\.uid) == [name])

        let event = try #require(try await events().first)
        let href = event.href
        try await admin.dav.delete(
            href.contains("/") ? admin.dav.resolve(href: href) : changed.url.appending(path: href))
        _ = await admin.sync.syncNow()
        #expect(try await events().isEmpty)
        let trash = CalendarTrashModel(login: try admin.login.id, center: admin.center)
        let looking = Task { await trash.show() }
        defer { looking.cancel() }
        #expect(await waitUntil { trash.lines?.contains { $0.title == name + " event" } == true })
        let line = try #require(trash.lines?.first { $0.title == name + " event" })
        #expect(line.calendar?.id == id && line.canChange)
        await trash.restore(line)
        #expect(trash.phase == .answered)
        #expect(await waitUntil { trash.lines?.contains { $0.title == name + " event" } == false })
        _ = await admin.sync.syncNow()
        #expect(try await events().map(\.uid) == [name])

        // Alice leaves a calendar that is shared with her, and it stays for its owner.
        await sharing.share(with: person)
        _ = await alice.sync.syncNow()
        #expect(await waitUntil { (try? alice.info(name)) != nil })
        let shared = try alice.info(name)
        #expect(CalendarRemoval.kind(of: shared) == .leave && !shared.canShare)
        try await remove(shared, alice)
        #expect(try await alice.onServer(name) == nil)
        #expect(try await admin.onServer(name) != nil)

        // Delete with everything in it: into the bin, back, and again.
        try await remove(try admin.info(name), admin)
        #expect(try await admin.onServer(name) == nil)
        await trash.refresh()
        #expect(
            await waitUntil { trash.lines?.contains { $0.item.kind == .calendar && $0.title.hasPrefix(name) } == true })
        await trash.restore(
            try #require(trash.lines?.first { $0.item.kind == .calendar && $0.title.hasPrefix(name) }))
        #expect(trash.phase == .answered)
        #expect(try await admin.onServer(name) != nil)
    }

    /// Asks, takes it back, asks again, and waits for the time to undo it to be over.
    private func remove(_ calendar: CalendarInfo, _ live: Live) async throws {
        for isFinal in [false, true] {
            await live.center.askToRemove(calendar, in: live.shell.view)
            await live.center.remove(try #require(live.center.question?.removal))
            live.center.cancelRemoval()
            await live.drainer.drain()
            #expect(try await live.store.pendingOperations(loginId: live.loginId).count == 1)
            if !isFinal { await live.center.undo(try #require(live.center.removed.first)) }
        }
        try await Task.sleep(for: .seconds(13))
        try await live.send()
        #expect(live.center.failure == nil)
    }
}
