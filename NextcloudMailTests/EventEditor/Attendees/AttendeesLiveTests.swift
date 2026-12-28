// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// Inviting somebody of a real server, off unless asked for. It makes two events in the personal calendar
/// of the user, one of which reaches the guest, and takes all of it away again on both sides:
///
/// ```
/// TEST_RUNNER_NCMAIL_LIVE_ATTENDEES=http://nextcloud.local TEST_RUNNER_NCMAIL_LIVE_USER=admin \
///   TEST_RUNNER_NCMAIL_LIVE_PASSWORD=admin TEST_RUNNER_NCMAIL_LIVE_GUEST=user2 \
///   TEST_RUNNER_NCMAIL_LIVE_GUEST_PASSWORD=user2 TEST_RUNNER_NCMAIL_LIVE_NO_ADDRESS=alice \
///   xcodebuild … test -only-testing:NextcloudMailTests/AttendeesLiveTests
/// ```
@Suite(
    "Attendees against a live server", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCMAIL_LIVE_ATTENDEES"] != nil))
@MainActor
struct AttendeesLiveTests {
    @MainActor
    private struct Live {
        let dav: DAVClient
        let guestDAV: DAVClient
        let store: MailStore
        let sync: CalendarSync
        let scheduling: SchedulingSync
        let services: EventEditorServices
        let drainer: OperationDrainer
        let loginId: Int64
        let personal: Int64
        let home: URL
        let guestHome: URL

        /// The object as the server has it, its own changes included.
        func onServer(_ title: String) async throws -> ICalendar {
            let row = try #require(try await store.calendars(loginId: loginId).first { $0.id == personal })
            let object = try #require(
                try await store.calendarObjects(overlapping: 0..<4_000_000_000)
                    .first { $0.calendarId == personal && $0.summary == title })
            let found = try await dav.calendarMultiget(dav.resolve(href: row.url), hrefs: [object.href])
            return try ICalendar.parse(try #require(found.first?.calendarData))
        }

        func save(_ model: EventEditorModel) async throws {
            await model.save(.occurrence)
            #expect(model.failure == nil && model.question == nil && model.conflict == nil)
            await drainer.drain()
            #expect(try await store.pendingOperations(loginId: loginId).isEmpty)
        }

        func open(_ title: String, _ slot: String) async throws -> EventEditorModel {
            _ = await sync.syncNow()
            let object = try #require(
                try await store.calendarObjects(overlapping: 0..<4_000_000_000)
                    .first { $0.calendarId == personal && $0.summary == title })
            let model = try #require(
                try await EventEditorModel.existing(
                    objectId: object.id, recurrenceID: ICalRecurrenceID(rawValue: slot), services: services))
            model.isEditing = true
            return model
        }
    }

    private static let prefix = "ncmail-ws54-"

    private func value(_ name: String) throws -> String {
        try #require(ProcessInfo.processInfo.environment["NCMAIL_LIVE_" + name])
    }

    private func live() async throws -> Live {
        let server = try #require(URL(string: try value("ATTENDEES")))
        let name = try value("USER")
        let guest = try value("GUEST")
        let store = try MailStore.inMemory()
        let credentials = BasicCredentials(loginName: name, appPassword: try value("PASSWORD"))
        let dav = DAVClient(server: server, credentials: credentials)
        let identity = ServerIdentity(serverURL: server, loginName: name)
        let loginId = try #require(try await store.ensureLogin(identity).id)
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
        let scheduling = SchedulingSync(
            store: store, dav: dav,
            client: MailClient(server: server, credentials: credentials, clientVersion: "test"), loginId: loginId,
            snapshot: { nil })
        await scheduling.apply(conditions: MirrorConditions(isOffline: false))
        var services = EventEditorServices(
            store: store, clock: shell.clock, logins: { shell.catalog.logins }, writer: { _ in queue.calendar })
        services.scheduling = { _ in scheduling }
        func home(_ user: String) -> URL {
            server.appending(path: "remote.php/dav/calendars/\(user)", directoryHint: .isDirectory)
        }
        return Live(
            dav: dav,
            guestDAV: DAVClient(
                server: server,
                credentials: BasicCredentials(loginName: guest, appPassword: try value("GUEST_PASSWORD"))),
            store: store, sync: sync, scheduling: scheduling, services: services,
            drainer: OperationDrainer(store: store, loginId: loginId, configuration: configuration), loginId: loginId,
            personal: try #require(
                try await store.calendars(loginId: loginId).first { $0.url.hasSuffix("/personal/") }?.id),
            home: home(name), guestHome: home(guest))
    }

    /// Everything of this run in every calendar and the inbox of one user, and then in their trash bin.
    private func cleanUp(_ dav: DAVClient, _ home: URL, _ title: String) async throws {
        let calendars = try await dav.calendarHome(home)
        for folder in calendars.calendars.map(\.url) {
            guard let hrefs = try? await dav.syncCollection(folder, token: nil).changed.map(\.href), !hrefs.isEmpty
            else { continue }
            for object in try await dav.calendarMultiget(folder, hrefs: hrefs)
            where object.calendarData?.contains(title) == true {
                try? await dav.delete(dav.resolve(href: object.href))
            }
        }
        // The inbox keeps every invitation, and does not say what is new in it.
        let inbox = home.appending(path: "inbox", directoryHint: .isDirectory)
        func messages() async throws -> [DAVResource] {
            try await dav.propfind(inbox, depth: .one, properties: [.calendarData])
                .filter { $0.calendarData?.contains(title) == true }
        }
        for message in try await messages() { try await dav.delete(dav.resolve(href: message.href)) }
        #expect(try await messages().isEmpty)
        guard let bin = calendars.trashBin else { return }
        for object in try await dav.trashedObjects(in: bin) where object.calendarData.contains(title) {
            try await dav.delete(object.url)
        }
        #expect(try await !dav.trashedObjects(in: bin).contains { $0.calendarData.contains(title) })
    }

    private func copies(_ live: Live, _ title: String) async throws -> [ICalendar] {
        let folder = live.guestHome.appending(path: "personal", directoryHint: .isDirectory)
        let hrefs = try await live.guestDAV.syncCollection(folder, token: nil).changed.map(\.href)
        return try await live.guestDAV.calendarMultiget(folder, hrefs: hrefs).compactMap(\.calendarData)
            .filter { $0.contains(title) }.map(ICalendar.parse)
    }

    @Test("find, ask, invite, move to a suggested time, and remove")
    func everything() async throws {
        let live = try await live()
        let title = Self.prefix + UUID().uuidString.prefix(8).lowercased()
        var failure: (any Error)?
        do { try await run(live, title) } catch { failure = error }
        try await cleanUp(live.dav, live.home, title)
        try await cleanUp(live.guestDAV, live.guestHome, title)
        if let failure { throw failure }
    }

    private func new(_ title: String, _ live: Live) async throws -> EventEditorModel {
        try #require(
            try await EventEditorModel.new(
                EventSeed(start: try GridFixture().date("2027-03-09 10:00"), title: title, calendarId: live.personal),
                day: live.services.clock.today, services: live.services))
    }

    private func find(_ term: String, _ model: EventEditorModel) async throws -> [AttendeeSuggestion] {
        let finder = AttendeeFinder(services: model.services)
        let group = try #require(model.group)
        let task = Task { await finder.find(term, in: group.people, invited: model.invited) }
        defer { task.cancel() }
        #expect(await waitUntil { !finder.suggestions.isEmpty })
        return finder.suggestions
    }

    private func run(_ live: Live, _ title: String) async throws {
        let model = try await new(title, live)
        // Somebody without an address is found, and cannot be invited.
        let nobody = try await find(try value("NO_ADDRESS"), model)
        #expect(!nobody.contains(where: \.canBeChosen) && !nobody.isEmpty)
        let found = try await find(try value("GUEST"), model)
        guard case .person(let guest) = try #require(found.first { $0.canBeChosen }).choice else {
            Issue.record("a user is a person")
            return
        }
        model.invite([guest])
        let me = try #require(model.organizer?.email.lowercased())
        let them = guest.email.lowercased()

        // A first event makes the guest busy, once it reached their calendar.
        try await live.save(model)
        var sent = try await live.onServer(title)
        let line = try #require(sent.events.first?.attendee(matching: them))
        #expect(line.partstat == .needsAction)
        #expect(
            sent.events.first?.component.property("ATTENDEE")?.parameterValues("SCHEDULE-STATUS").first?.hasPrefix("1.")
                == true)
        #expect(sent.events.first?.organizer?.email?.lowercased() == me)
        #expect(try await copies(live, title).count == 1)

        // Another at the same time, with somebody nobody knows as well.
        let second = try await new(title + "-second", live)
        let stranger = try value("NO_ADDRESS") + "@nextcloud.local"
        second.invite([guest, EventInvitee(email: stranger)])
        let times = AttendeeTimes(services: live.services)
        let query = try #require(second.timesQuery(for: second.peopleToAsk, around: second.time))
        let following = Task { await times.follow(query, ownTimes: second.savedTimes, wantsDetails: true) }
        defer { following.cancel() }
        #expect(await waitUntil { times.answered.count == 3 })
        #expect(times.attendance(of: me, at: second.time) == .busy)
        #expect([.busy, .tentative].contains(times.attendance(of: them, at: second.time)))
        #expect(times.attendance(of: stranger, at: second.time) == .unknown)
        #expect(times.attendance(of: them, at: second.time.with(start: "2027-03-09 11:00")) == .free)
        let better = try #require(second.suggestedTimes(times, limit: 1).first)
        #expect(better.start == (try GridFixture().date("2027-03-09 11:00")))
        second.move(to: better, isAllDay: false)
        // The stranger would be sent a mail.
        second.draft.remove(try #require(second.draft.allGuests.first { $0.email == stranger }))
        try await live.save(second)
        sent = try await live.onServer(title + "-second")
        #expect(sent.events.first?.component.property("DTSTART")?.rawValue == "20270309T110000")

        // The saved event is not in its own way.
        let again = try await live.open(title, "20270309T090000Z")
        let own = AttendeeTimes(services: live.services)
        let ownQuery = try #require(again.timesQuery(for: again.peopleToAsk, around: again.time))
        let watching = Task { await own.follow(ownQuery, ownTimes: again.savedTimes, wantsDetails: false) }
        defer { watching.cancel() }
        #expect(await waitUntil { own.answered.count == 2 })
        #expect(own.attendance(of: them, at: again.time) == .free)

        // Taking the guest off cancels it for them and takes the organiser's line too.
        again.draft.remove(try #require(again.draft.guests.first))
        try await live.save(again)
        sent = try await live.onServer(title)
        #expect(sent.events.first?.attendees.isEmpty == true && sent.events.first?.organizer == nil)
        let left = try await copies(live, title).filter { $0.events.first?.component.text("SUMMARY") == title }
        #expect(left.allSatisfy { $0.events.first?.component.text("STATUS") == "CANCELLED" })
    }
}

extension DateInterval {
    fileprivate func with(start: String) -> DateInterval {
        (try? GridFixture().date(start)).map { DateInterval(start: $0, duration: duration) } ?? self
    }
}
