// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// One user of the dev server invites another, and the card is the only thing that answers.
///
/// The events are real; only the mail around the invitation is put into the mirror here, with the
/// object the organiser saved. Nobody outside the server is invited, and every object is deleted for
/// good afterwards.
///
/// ```
/// TEST_RUNNER_NCMAIL_LIVE_WS56=http://nextcloud.local \
///   xcodebuild … test -only-testing:NextcloudMailTests/InvitationLiveTests
/// ```
///
/// Alice needs an email address in her profile for all of it. Without one the server delivers her
/// invitation but not the reply (`SCHEDULE-STATUS=3.7`), and her copy is left out with a line that says so.
@Suite("Invitations against a live server", .serialized)
@MainActor
struct InvitationLiveTests {
    nonisolated private static let server = ProcessInfo.processInfo.environment["NCMAIL_LIVE_WS56"].flatMap(URL.init)
    private static let prefix = "ncmail-ws56-"

    /// One user of the server with a mirror of their calendars.
    private struct Person {
        let name: String
        let server: URL
        let store: MailStore
        let loginId: Int64
        let client: DAVClient
        let sync: CalendarSync
        let drainer: OperationDrainer
        let queue: MutationQueue
        /// As it stands behind ORGANIZER and ATTENDEE.
        let address: String
        var email: String { address.replacingOccurrences(of: "mailto:", with: "") }

        init(_ name: String, at server: URL) async throws {
            self.name = name
            self.server = server
            store = try MailStore.inMemory()
            let credentials = BasicCredentials(loginName: name, appPassword: name)
            let identity = ServerIdentity(serverURL: server.absoluteString, loginName: name)
            let loginId = try #require(try await store.ensureLogin(identity).id)
            self.loginId = loginId
            _ = try await store.upsert(accounts: [
                AccountWrite(identity: identity, remoteId: 1, name: name, emailAddress: "\(name)@mail.example.invalid")
            ])
            let client = DAVClient(server: server, credentials: credentials)
            self.client = client
            let configuration = MutationQueueConfiguration(calendar: CalendarWriteSender(store: store, client: client))
            // Nothing wakes the drainer: rows wait, as offline, until the test drains.
            let queue = MutationQueue(store: store, configuration: configuration)
            self.queue = queue
            drainer = OperationDrainer(store: store, loginId: loginId, configuration: configuration)
            sync = CalendarSync(
                store: store, client: client, loginId: loginId,
                pendingWrites: { (try? await queue.pendingDAVWrites(loginId: loginId)) ?? [] }, snapshot: { nil })
            _ = try #require(await sync.syncNow())
            let json = try #require(
                try await store.metaValue(forKey: MailStore.calendarOwnAddressesKey(loginId: loginId)))
            let addresses = try JSONDecoder().decode([String].self, from: Data(json.utf8))
            // Alice may have no email. The server knows her by her principal as well.
            address =
                addresses.first.map { "mailto:" + $0 } ?? "/remote.php/dav/principals/users/\(name)/"
        }

        func request(_ method: String, _ path: String, _ body: String? = nil) async throws -> (Int, String) {
            var request = URLRequest(url: try #require(URL(string: path, relativeTo: server)))
            request.httpMethod = method
            request.httpBody = body.map { Data($0.utf8) }
            request.setValue("text/calendar; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.setValue("1", forHTTPHeaderField: "X-NC-CalDAV-No-Trashbin")
            request.setValue(
                "Basic " + Data("\(name):\(name)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSessionTransport().send(request)
            return (response.statusCode, String(decoding: data, as: UTF8.self))
        }

        func path(_ file: String) -> String { "/remote.php/dav/calendars/\(name)/personal/\(file)" }
    }

    private static func ics(_ uid: String, _ lines: [String], start: Date, method: String? = nil) -> String {
        let zone = "Europe/Berlin"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: zone)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        return
            (["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//ncmail//EN"]
            + [method.map { "METHOD:\($0)" }].compactMap(\.self) + [
                "BEGIN:VEVENT", "UID:\(uid)", "DTSTAMP:20261224T000000Z", "SEQUENCE:0",
                "DTSTART;TZID=\(zone):\(formatter.string(from: start))", "DURATION:PT1H",
            ] + lines + ["END:VEVENT", "END:VCALENDAR", ""]).joined(separator: "\r\n")
    }

    /// Admin's answers, series first, as the server has them for both.
    private func expectAnswers(_ answers: [ICalPartstat], uid: String, _ admin: Person, _ alice: Person) async throws {
        func found(_ person: Person, _ path: String) async throws -> [ICalPartstat?] {
            let (status, text) = try await person.request("GET", path)
            try #require(status == 200)
            return try ICalendar.parse(text).events.map { $0.attendee(matching: admin.email)?.partstat }
        }
        let held = try #require(try await admin.store.calendarObjects(uid: uid, loginId: admin.loginId).first)
        #expect(try await found(admin, held.href) == answers)
        guard alice.address.hasPrefix("mailto:") else {
            FileHandle.standardError.write(Data("  [not checked] alice's copy: she has no email address\n".utf8))
            return
        }
        #expect(try await found(alice, alice.path("\(uid).ics")) == answers)
    }

    /// The next Thursday but one at ten, on the clock of Berlin.
    private func start() throws -> Date {
        let calendar = try GridFixture().calendar
        let day = try #require(calendar.date(byAdding: .day, value: 7, to: calendar.startOfDay(for: .now)))
        let thursday = DateComponents(hour: 10, weekday: 5)
        return try #require(calendar.nextDate(after: day, matching: thursday, matchingPolicy: .nextTime))
    }

    private func card(_ admin: Person, _ ics: String) async throws -> (MessageCalendarModel, Task<Void, Never>) {
        let account = try #require(try await admin.store.accounts().first)
        let inbox = try #require(
            try await admin.store.upsert(
                mailboxes: [MailboxWrite(accountId: account.id, remoteId: 1, name: "INBOX", displayName: "Inbox")],
                accountId: account.id
            ).first)
        let id = try #require(
            try await admin.store.upsert(envelopes: [
                EnvelopeWrite(
                    remoteId: 1, mailboxId: inbox.id, accountId: account.id, sentAt: 1, syncedAt: 1,
                    subject: "Invitation")
            ]).first)
        try await admin.store.upsert(
            body: MessageBodyWrite(
                fetchedAt: 1, schedulingJSON: try CalendarInvitationTests.scheduling(method: "REQUEST", ics)), for: id)
        let model = MessageCalendarModel(
            services: MessageViewServices(
                store: admin.store,
                client: MailClient(
                    server: admin.server, credentials: BasicCredentials(loginName: "x", appPassword: "x"),
                    clientVersion: "test"), server: admin.server, queue: admin.queue))
        let context = MessageCalendarModel.Context(
            messageId: id, remoteId: 1, accountId: account.id, loginId: admin.loginId)
        let task = Task { await model.run(context) }
        #expect(await waitUntil { !model.readings.isEmpty && !model.eventCalendars.isEmpty })
        return (model, task)
    }

    @Test(.enabled(if: server != nil), .timeLimit(.minutes(3)))
    func anInvitationIsAnsweredFromTheCard() async throws {
        let server = try #require(Self.server)
        let alice = try await Person("alice", at: server)
        let admin = try await Person("admin", at: server)
        let uid = Self.prefix + UUID().uuidString
        let clash = Self.prefix + "clash-" + UUID().uuidString
        let start = try start()
        let people = [
            "SUMMARY:\(Self.prefix)tasting", "ORGANIZER;CN=alice:\(alice.address)",
            "ATTENDEE;CN=alice;PARTSTAT=ACCEPTED:\(alice.address)",
            "ATTENDEE;CN=admin;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:\(admin.address)",
        ]
        do {
            let supplier = Self.ics(clash, ["SUMMARY:\(Self.prefix)supplier"], start: start.addingTimeInterval(1_800))
            #expect(try await admin.request("PUT", admin.path("\(clash).ics"), supplier).0 == 201)
            #expect(
                try await alice.request("PUT", alice.path("\(uid).ics"), Self.ics(uid, people, start: start)).0 == 201)
            _ = await admin.sync.syncNow()

            let (model, task) = try await card(admin, Self.ics(uid, people, start: start, method: "REQUEST"))
            defer { task.cancel() }
            let invitation = try #require(model.invitations.first)
            #expect(model.readings[invitation.id]?.state == .invited)
            // Scheduling has delivered it already, so nothing is drawn twice.
            #expect(model.readings[invitation.id]?.isMissingFromCalendar == false)
            #expect(model.proposal == nil)

            let shell = CalendarShell(store: admin.store)
            shell.catalog.watch([("admin", ServerIdentity(serverURL: server.absoluteString, loginName: "admin"))])
            #expect(
                await waitUntil { shell.catalog.logins.first?.addresses.isEmpty == false && shell.catalog.isLoaded })
            let query = CalendarBusyQuery(
                times: model.busyTimes, uid: uid, logins: shell.catalog.logins, timeZone: shell.clock.timeZone)
            let busy = Task { await shell.followBusy(query) { model.set(clashes: $0) } }
            defer { busy.cancel() }
            #expect(await waitUntil { model.clashes != nil })
            #expect(model.clashes?.first?.map(\.title) == ["\(Self.prefix)supplier"])

            let waiting = WaitingInvitationsModel()
            let list = Task {
                await waiting.run(
                    store: admin.store, logins: shell.catalog.logins, now: .now, timeZone: shell.clock.timeZone)
            }
            defer { list.cancel() }
            #expect(await waitUntil { waiting.invitations.contains { $0.object.uid == uid } })

            let target = CalendarObjects.preferred(model.eventCalendars)
            await model.answer(invitation, .accepted, comment: "See you there", in: target)
            #expect(await waitUntil { model.readings[invitation.id]?.state == .answered(.accepted) })
            #expect(await waitUntil { !waiting.invitations.contains { $0.object.uid == uid } })
            await admin.drainer.drain()
            #expect(try await admin.queue.pendingDAVWrites(loginId: admin.loginId).isEmpty)
            try await expectAnswers([.accepted], uid: uid, admin, alice)

            // On the web, admin changes their mind.
            let held = try #require(try await admin.store.calendarObjects(uid: uid, loginId: admin.loginId).first)
            let (_, text) = try await admin.request("GET", held.href)
            var event = try #require(try ICalendar.parse(text).events.first)
            event.setParticipation(of: admin.email, to: .declined)
            var changed = try ICalendar.parse(text)
            changed.replaceEvent(event)
            #expect(
                try await admin.request("PUT", held.href, String(decoding: changed.serialize(), as: UTF8.self)).0 == 204
            )
            _ = await admin.sync.syncNow()
            #expect(await waitUntil { model.readings[invitation.id]?.state == .answered(.declined) })
            try await expectAnswers([.declined], uid: uid, admin, alice)
        } catch { Issue.record(error) }
        // Admin's copy goes with alice's: deleting it cancels it there, and that is deleted too.
        try await clean(admin, alice, uid: uid, others: [admin.path("\(clash).ics")])
    }

    @Test(.enabled(if: server != nil), .timeLimit(.minutes(3)))
    func oneDateOfASeriesIsDeclined() async throws {
        let server = try #require(Self.server)
        let alice = try await Person("alice", at: server)
        let admin = try await Person("admin", at: server)
        let uid = Self.prefix + UUID().uuidString
        let start = try start()
        let lines = [
            "SUMMARY:\(Self.prefix)weekly", "RRULE:FREQ=WEEKLY;COUNT=5", "ORGANIZER;CN=alice:\(alice.address)",
            "ATTENDEE;CN=admin;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:\(admin.address)",
        ]
        do {
            #expect(
                try await alice.request("PUT", alice.path("\(uid).ics"), Self.ics(uid, lines, start: start)).0 == 201)
            _ = await admin.sync.syncNow()
            let (model, task) = try await card(admin, Self.ics(uid, lines, start: start, method: "REQUEST"))
            defer { task.cancel() }
            let invitation = try #require(model.invitations.first)
            let target = CalendarObjects.preferred(model.eventCalendars)
            await model.answer(invitation, .accepted, comment: nil, in: target)
            await admin.drainer.drain()
            let second = try #require(model.readings[invitation.id]?.dates[1])
            await model.answer(invitation, .declined, comment: nil, on: second.id, in: target)
            #expect(model.failure == nil)
            await admin.drainer.drain()
            #expect(try await admin.queue.pendingDAVWrites(loginId: admin.loginId).isEmpty)
            #expect(model.conflicts.isEmpty)
            // The series is accepted, and that date declined.
            try await expectAnswers([.accepted, .declined], uid: uid, admin, alice)
            #expect(await waitUntil { model.readings[invitation.id]?.answeredDates.map(\.date) == [second] })
        } catch { Issue.record(error) }
        try await clean(admin, alice, uid: uid, others: [])
    }

    private func clean(_ admin: Person, _ alice: Person, uid: String, others: [String]) async throws {
        for path in others { _ = try await admin.request("DELETE", path) }
        _ = try await alice.request("DELETE", alice.path("\(uid).ics"))
        _ = await admin.sync.syncNow()
        for copy in try await admin.store.calendarObjects(uid: uid, loginId: admin.loginId) {
            _ = try await admin.request("DELETE", copy.href)
        }
        _ = await admin.sync.syncNow()
        #expect(try await admin.store.calendarObjects(uid: uid, loginId: admin.loginId).isEmpty)
        // The server puts them in the trash bin all the same.
        for person in [admin, alice] {
            let home = person.client.resolve(href: "/remote.php/dav/calendars/\(person.name)/")
            guard let bin = try await person.client.calendarHome(home).trashBin else { continue }
            for object in try await person.client.trashedObjects(in: bin)
            where object.calendarData.contains(Self.prefix) {
                try await person.client.delete(object.url)
            }
            #expect(try await !person.client.trashedObjects(in: bin).contains { $0.calendarData.contains(Self.prefix) })
        }
    }
}
