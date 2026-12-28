// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import Testing

@testable import NCMailSync

/// Every kind of calendar write against a real server, with `curl` as the other client that
/// edits in between. Off by default.
///
/// Needs two calendars of the first user named `ncmail-ws50-a` and `ncmail-ws50-b`, and a second
/// user with an email address for the invitation. Creates two more calendars, of the ten a user
/// may create in an hour, and removes everything it made except the first two.
///
/// ```
/// NCMAIL_LIVE_CALENDAR_WRITES=http://nextcloud.local NCMAIL_LIVE_USER=admin NCMAIL_LIVE_PASSWORD=admin \
///   NCMAIL_LIVE_SECOND_USER=user2 NCMAIL_LIVE_SECOND_PASSWORD=user2 \
///   swift test --build-system native --filter CalendarWritesLive
/// ```
@Suite("Calendar writes against a live server", .serialized)
struct CalendarWritesLiveTests {
    private static let server = ProcessInfo.processInfo.environment["NCMAIL_LIVE_CALENDAR_WRITES"]

    fileprivate struct Login {
        let client: DAVClient
        let store: MailStore
        let loginId: Int64
        let queue: MutationQueue
        let drainer: OperationDrainer
        let address: String
        let credentials: String
        var writer: CalendarWriter { queue.calendar }
        var principal: String { "principal:principals/users/" + credentials.prefix { $0 != ":" } }

        func calendar(_ name: String) async throws -> CalendarRecord {
            try #require(try await store.calendars(loginId: loginId).first { $0.url.hasSuffix("/\(name)/") })
        }

        func id(_ name: String) async throws -> Int64 { try #require(try await calendar(name).id) }

        func object(_ uid: String) async throws -> CalendarObjectRecord {
            try #require(try await store.calendarObjects(uid: uid, loginId: loginId).first)
        }

        func edit(_ uid: String, _ change: (inout ICalComponent) -> Void) async throws {
            let object = try await object(uid)
            try await writer.save(.updated(try ICalendar.parse(object.ics).edited(change)), to: object)
        }

        func waiting() async throws -> Int { try await queue.pendingDAVWrites(loginId: loginId).count }

        /// What the server has at `href`, or nil.
        func onServer(_ href: String) async throws -> (event: ICalEvent, etag: String?)? {
            let folder = client.resolve(href: href).deletingLastPathComponent()
            let found = try await client.calendarMultiget(folder, hrefs: [href]).first { $0.calendarData != nil }
            guard let found, let text = found.calendarData, let event = try ICalendar.parse(text).events.first else {
                return nil
            }
            return (event, found.etag)
        }

        /// Whether the mirror's ETag is the server's.
        func isSettled(_ uid: String) async throws -> Bool {
            let row = try await object(uid)
            let etag = try await onServer(row.href)?.etag
            return etag != nil && row.etag == etag
        }
    }

    private func login(_ user: String, _ password: String, store: MailStore) async throws -> Login {
        let environment = ProcessInfo.processInfo.environment
        let server = try #require(Self.server.flatMap(URL.init(string:)))
        let name = try #require(environment[user])
        let secret = try #require(environment[password])
        let client = DAVClient(server: server, credentials: BasicCredentials(loginName: name, appPassword: secret))
        // No mail account anywhere in this test.
        let loginId = try #require(
            try await store.ensureLogin(ServerIdentity(serverURL: server, loginName: name)).id)
        let sync = CalendarSync(
            store: store, client: client, loginId: loginId, pendingWrites: { [] }, snapshot: { nil })
        _ = try #require(await sync.syncNow())
        let addresses = try await client.principal(try await client.currentUserPrincipal()).addresses
        let json = String(decoding: try JSONEncoder().encode(addresses.map { $0.lowercased() }), as: UTF8.self)
        try await store.setMetaValue(json, forKey: MailStore.calendarOwnAddressesKey(loginId: loginId))
        let configuration = MutationQueueConfiguration(calendar: CalendarWriteSender(store: store, client: client))
        return Login(
            client: client, store: store, loginId: loginId,
            queue: MutationQueue(store: store, configuration: configuration),
            drainer: OperationDrainer(store: store, loginId: loginId, configuration: configuration),
            address: try #require(addresses.first).lowercased(), credentials: "\(name):\(secret)")
    }

    /// The other client: reads the object with `curl`, replaces lines of it, and PUTs it back.
    private func curlEdit(_ login: Login, _ href: String, _ replacements: [String: String]) async throws {
        let url = login.client.resolve(href: href).absoluteString
        var text = try curl(["-u", login.credentials, url])
        for (old, new) in replacements { text = text.replacingOccurrences(of: old, with: new) }
        let file = FileManager.default.temporaryDirectory.appending(path: "ws50-\(UUID().uuidString).ics")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(text.utf8).write(to: file)
        let status = try curl([
            "-u", login.credentials, "-X", "PUT", "-H", "Content-Type: text/calendar; charset=utf-8",
            "--data-binary", "@\(file.path)", "-o", "/dev/null", "-w", "%{http_code}", url,
        ])
        #expect(status == "204")
    }

    private func curl(_ arguments: [String]) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-s"] + arguments
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private func measured(_ text: String) {
        FileHandle.standardError.write(Data("  [measured] live WS-50: \(text)\n".utf8))
    }

    private func drain(_ login: Login, _ what: String) async throws {
        let started = ContinuousClock.now
        await login.drainer.drain()
        measured("\(what) in \(ContinuousClock.now - started)")
    }

    private func series(_ uid: String, attendees: [String] = [], repeating: Bool = true) throws -> ICalendar {
        var lines = [
            "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//ncmail ws50//EN", "BEGIN:VEVENT", "UID:\(uid)",
            "DTSTAMP:20261224T100000Z", "DTSTART;TZID=Europe/Berlin:20270104T093000",
            "DTEND;TZID=Europe/Berlin:20270104T100000", "SUMMARY:WS50 scratch",
        ]
        if repeating { lines.append("RRULE:FREQ=DAILY;COUNT=10") }
        if let organizer = attendees.first {
            lines.append("ORGANIZER:mailto:\(organizer)")
            lines += attendees.map { "ATTENDEE;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:\($0)" }
        }
        return try ICalendar.parse((lines + ["END:VEVENT", "END:VCALENDAR", ""]).joined(separator: "\r\n"))
    }

    @Test(.enabled(if: CalendarWritesLiveTests.server != nil), .timeLimit(.minutes(5)))
    func eventsAndTasks() async throws {
        let me = try await login("NCMAIL_LIVE_USER", "NCMAIL_LIVE_PASSWORD", store: try MailStore.inMemory())
        let (a, b) = (try await me.id("ncmail-ws50-a"), try await me.id("ncmail-ws50-b"))
        let uid = "ws50-live-\(UUID().uuidString)"

        // Create, with three edits before it goes out.
        let href = try await me.writer.create(try series(uid), in: a)
        for title in ["One", "Two", "Three"] { try await me.edit(uid) { $0.setProperty("SUMMARY", to: title) } }
        try await drain(me, "a create with three edits folded in")
        #expect(try await me.onServer(href)?.event.summary == "Three")
        #expect(try await me.isSettled(uid))

        // Update.
        try await me.edit(uid) { $0.setProperty("LOCATION", to: "Room 1") }
        try await drain(me, "an update")
        #expect(try await me.isSettled(uid))

        // 412 on text: both changes stay.
        try await me.edit(uid) { $0.setProperty("DESCRIPTION", to: "Mine") }
        try await curlEdit(me, href, ["LOCATION:Room 1": "LOCATION:Room 9"])
        try await drain(me, "a 412 merged")
        let merged = try #require(try await me.onServer(href)?.event)
        #expect(merged.location == "Room 9" && merged.eventDescription == "Mine")
        #expect(try await me.isSettled(uid))

        // 412 on time: parked, then mine, then theirs.
        for choice in [CalendarConflict.Choice.mine, .theirs] {
            let before = try #require(try await me.onServer(href)?.event.start?.raw)
            let (ours, others) =
                choice == .mine ? ("20270104T110000", "20270104T150000") : ("20270104T120000", "20270104T160000")
            try await me.edit(uid) { $0.setTime(ours, "20270104T170000") }
            try await curlEdit(me, href, [before: others])
            await me.drainer.drain()
            let conflict = try #require(
                CalendarConflict.all(in: try await me.store.pendingOperations(loginId: me.loginId)).first)
            #expect(conflict.reason == .time)
            #expect(conflict.theirs?.events.first?.start?.raw == others)
            #expect(try await me.onServer(href)?.event.start?.raw == others)
            try await me.writer.resolve(conflict.id, loginId: me.loginId, keeping: choice)
            await me.drainer.drain()
            #expect(try await me.onServer(href)?.event.start?.raw == (choice == .mine ? ours : others))
            #expect(try await me.isSettled(uid))
            #expect(try await me.waiting() == 0)
        }

        // This and future.
        let object = try await me.object(uid)
        let calendar = try ICalendar.parse(object.ics)
        let week = Date(timeIntervalSince1970: 1_799_020_800)
        let shown = calendar.occurrences(in: week..<week.addingTimeInterval(4 * 86_400), displayZone: .gmt).occurrences
        let start = try #require(shown.last?.recurrenceID)
        var later = try #require(calendar.component(at: start))
        later.setProperty("SUMMARY", to: "Later")
        try await me.writer.save(
            try calendar.changing(start, to: later, scope: .future, newUID: uid + "-f"), to: object)
        try await drain(me, "this and future")
        let future = try await me.object(uid + "-f")
        #expect(try await me.onServer(future.href)?.event.summary == "Later")
        #expect(try await me.onServer(href)?.event.recurrenceRule?.contains("UNTIL") == true)
        #expect(try await me.isSettled(uid))

        // Move, with an edit on each side of it.
        try await me.edit(uid) { $0.setProperty("SUMMARY", to: "Moving") }
        try await me.writer.move(try await me.object(uid), to: b)
        try await me.edit(uid) { $0.setProperty("LOCATION", to: "Room 3") }
        try await drain(me, "a move with two edits")
        let moved = try await me.object(uid)
        #expect(moved.calendarId == b)
        #expect(try await me.onServer(moved.href)?.event.location == "Room 3")
        #expect(try await me.onServer(href) == nil)
        #expect(try await me.isSettled(uid))

        // A task, if the calendar takes one.
        if try await me.calendar("ncmail-ws50-a").supportsTasks {
            var task = ICalendar()
            task.root.components = [ICalTodo(uid: uid + "-t", summary: "WS50 scratch").component]
            let href = try await me.writer.create(task, in: a)
            await me.drainer.drain()
            #expect(try await me.isTask(href))
            try await me.writer.delete(try await me.object(uid + "-t"))
        }

        // Deleted there while edited here: parked, and not created again.
        try await me.edit(uid + "-f") { $0.setProperty("SUMMARY", to: "Mine") }
        _ = try curl(["-u", me.credentials, "-X", "DELETE", me.client.resolve(href: future.href).absoluteString])
        await me.drainer.drain()
        let gone = try #require(
            CalendarConflict.all(in: try await me.store.pendingOperations(loginId: me.loginId)).first)
        #expect(gone.reason == .deleted)
        #expect(try await me.onServer(future.href) == nil)
        try await me.writer.resolve(gone.id, loginId: me.loginId, keeping: .theirs)

        // Delete.
        try await me.writer.delete(try await me.object(uid))
        try await drain(me, "a deletion")
        #expect(try await me.onServer(moved.href) == nil)
        #expect(try await me.waiting() == 0)
    }

    /// The answer meets the copy the server's scheduling delivered, and the organiser hears it.
    /// Then the organiser changes details while the attendee changes the answer.
    @Test(.enabled(if: CalendarWritesLiveTests.server != nil), .timeLimit(.minutes(5)))
    func invitations() async throws {
        let organiser = try await login("NCMAIL_LIVE_USER", "NCMAIL_LIVE_PASSWORD", store: try MailStore.inMemory())
        let attendee = try await login(
            "NCMAIL_LIVE_SECOND_USER", "NCMAIL_LIVE_SECOND_PASSWORD", store: try MailStore.inMemory())
        let uid = "ws50-live-\(UUID().uuidString)"
        let meeting = try series(uid, attendees: [organiser.address, attendee.address])
        let href = try await organiser.writer.create(meeting, in: try await organiser.id("ncmail-ws50-a"))
        await organiser.drainer.drain()
        // Scheduling wrote into the object, so its ETag had to be read back.
        #expect(try await organiser.object(uid).ics.contains("SCHEDULE-STATUS"))
        #expect(try await organiser.isSettled(uid))

        var invitation = meeting
        invitation.root.setProperty("METHOD", to: "REQUEST")
        let personal = try await attendee.id("personal")
        try await attendee.writer.answer(
            invitation, as: .accepted, comment: "See you", addresses: [attendee.address], in: personal)
        try await drain(attendee, "an answer onto scheduling's copy")
        let copy = try await attendee.object(uid)
        #expect(copy.href.contains("sabredav-"))
        #expect(copy.ownPartstat == "ACCEPTED")
        #expect(try await attendee.isSettled(uid))
        #expect(try await organiser.onServer(href)?.event.attendee(matching: attendee.address)?.partstat == .accepted)

        // The organiser's mirror does not know the answer yet: 412, and the answer stays.
        try await organiser.edit(uid) { $0.setProperty("LOCATION", to: "Room 5") }
        await organiser.drainer.drain()
        let event = try #require(try await organiser.onServer(href)?.event)
        #expect(event.location == "Room 5")
        #expect(event.attendee(matching: attendee.address)?.partstat == .accepted)

        // Moving it between the organiser's calendars tells nobody.
        try await organiser.writer.move(
            try await organiser.object(uid), to: try await organiser.id("ncmail-ws50-b"))
        let before = try await attendee.onServer(copy.href)?.etag
        await organiser.drainer.drain()
        #expect(try await organiser.waiting() == 0)
        #expect(try await attendee.onServer(copy.href)?.etag == before)

        try await organiser.writer.delete(try await organiser.object(uid))
        await organiser.drainer.drain()
        #expect(try await attendee.onServer(copy.href)?.event.status == "CANCELLED")
        try await attendee.client.delete(attendee.client.resolve(href: copy.href))
    }

    @Test(.enabled(if: CalendarWritesLiveTests.server != nil), .timeLimit(.minutes(5)))
    func calendarsAndTwoLogins() async throws {
        let store = try MailStore.inMemory()
        // The second user creates: the first one's ten calendars an hour go to recording fixtures.
        let me = try await login("NCMAIL_LIVE_SECOND_USER", "NCMAIL_LIVE_SECOND_PASSWORD", store: store)
        let other = try await login("NCMAIL_LIVE_USER", "NCMAIL_LIVE_PASSWORD", store: store)
        let list = CalendarSync(
            store: store, client: me.client, loginId: me.loginId,
            pendingWrites: { try await me.queue.pendingDAVWrites(loginId: me.loginId) }, snapshot: { nil })

        // Create, with an event in it before the server knows it.
        let created = try await me.writer.createCalendar(
            CalendarChange(name: "ncmail-ws50-live Été", color: "#aa3366", isTransparent: true),
            components: ["VEVENT", "VTODO"], loginId: me.loginId)
        let id = try #require(created.id)
        let uid = "ws50-live-\(UUID().uuidString)"
        try await me.writer.create(try series(uid, repeating: false), in: id)
        try await drain(me, "a new calendar with an event")
        #expect(try await me.isSettled(uid))

        // Every property.
        try await me.writer.update(
            calendarId: id,
            CalendarChange(
                name: "ncmail-ws50-live 2", color: "#3366aa", order: 42, isEnabled: false, isTransparent: false,
                isMuted: true, defaultAlarmPartDay: .seconds(-900), defaultAlarmFullDay: .seconds(32_400)))
        try await drain(me, "eight calendar properties")
        let url = try #require(URL(string: created.url))
        func remote() async throws -> RemoteCalendar? {
            try await me.client.calendarHome(url.deletingLastPathComponent()).calendars.first {
                $0.url.path() == url.path()
            }
        }
        var held = try #require(try await remote())
        #expect(held.displayName == "ncmail-ws50-live 2" && held.color == "#3366aa" && held.order == 42)
        #expect(held.isEnabled == false && held.isTransparent == false && held.isMuted == true)
        #expect(held.defaultAlarmPartDay == -900 && held.defaultAlarmFullDay == 32_400)
        try await me.writer.update(calendarId: id, CalendarChange(defaultAlarmPartDay: CalendarChange.Reminder.none))
        await me.drainer.drain()
        held = try #require(try await remote())
        #expect(held.defaultAlarmPartDay == nil && held.defaultAlarmFullDay == 32_400)

        // To the other login: copied there, then deleted here.
        try await me.writer.move(try await me.object(uid), to: try await other.id("personal"))
        await me.drainer.drain()
        #expect(try await me.waiting() == 1)
        try await drain(other, "a copy to another login")
        await me.drainer.drain()
        #expect(try await me.waiting() == 0)
        let copy = try await other.object(uid)
        #expect(try await other.onServer(copy.href) != nil)
        try await other.writer.delete(copy)
        await other.drainer.drain()

        // Leave a calendar the other user shared.
        let theirs = try #require(URL(string: try await other.calendar("personal").url))
        try await other.client.share(theirs, with: me.principal, readOnly: true)
        _ = try #require(await list.syncNow())
        let shared = try #require(
            try await store.calendars(loginId: me.loginId).first { $0.url.contains("personal_shared_by_") })
        try await me.writer.leaveCalendar(try #require(shared.id))
        await me.drainer.drain()
        _ = try #require(await list.syncNow())
        #expect(try await !store.calendars(loginId: me.loginId).contains { $0.url == shared.url })
        #expect(try await other.calendar("personal").url == theirs.absoluteString)

        // Subscribe, and delete both.
        let feed = try #require(URL(string: "http://nextcloud.local/index.php/ncmail-ws50.ics"))
        let subscription = try await me.writer.subscribe(
            to: feed, CalendarChange(name: "ncmail-ws50-feed", color: "#777777"), loginId: me.loginId)
        await me.drainer.drain()
        let home = url.deletingLastPathComponent()
        #expect(try await me.client.calendarHome(home).calendars.contains { $0.source == feed })
        try await me.writer.deleteCalendar(try #require(subscription.id))
        try await me.writer.deleteCalendar(id)
        try await drain(me, "two calendars deleted")
        let left = try await me.client.calendarHome(home).calendars
        #expect(!left.contains { $0.displayName?.hasPrefix("ncmail-ws50-live") == true || $0.source == feed })
        #expect(try await me.waiting() == 0)
        // Out of the trash too, where a deleted calendar stays for a month.
        try? await me.client.delete(url, permanently: true)
    }
}

extension CalendarWritesLiveTests.Login {
    fileprivate func isTask(_ href: String) async throws -> Bool {
        let folder = client.resolve(href: href).deletingLastPathComponent()
        return try await client.calendarMultiget(folder, hrefs: [href]).first?.calendarData?.contains("VTODO") == true
    }
}
