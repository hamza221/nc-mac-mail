// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// Both forms against a real server, off unless asked for. It makes one appointment configuration and
/// two proposals, one of which becomes a meeting, and takes everything away again, out of the trash bin
/// and the scheduling inbox too:
///
/// ```
/// TEST_RUNNER_NCMAIL_LIVE_BOOKING=http://nextcloud.local TEST_RUNNER_NCMAIL_LIVE_USER=admin \
///   TEST_RUNNER_NCMAIL_LIVE_PASSWORD=admin \
///   xcodebuild … test -only-testing:NextcloudMailTests/BookingLiveTests
/// ```
///
/// The only people written to are the login itself and `NCMAIL_LIVE_GUEST`, a user of the same server.
@Suite(
    "Booking against a live server", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCMAIL_LIVE_BOOKING"] != nil))
@MainActor
struct BookingLiveTests {
    @MainActor
    private struct Live {
        let client: MailClient
        let dav: DAVClient
        let store: MailStore
        let calendars: CalendarSync
        let shell: CalendarShell
        let center: BookingCenter
        let loginId: Int64
        let home: URL
        let ownAddress: String

        func configs() async throws -> [AppointmentConfig] {
            try await client.get(.appointmentConfigs).data.filter { $0.settings.name.hasPrefix(BookingLiveTests.prefix) }
        }

        func proposals() async throws -> [MeetingProposal] {
            try await client.post(.proposals).filter { $0.title.hasPrefix(BookingLiveTests.prefix) }
        }

        func appointment(_ start: AppointmentFormModel.Start) async throws -> AppointmentFormModel {
            center.open(start, in: try #require(center.accounts(with: .appointments).first), view: nil)
            await center.settle()
            guard case .appointment(let form)? = center.session?.content else { throw BookingFixture.Missing() }
            return form
        }

        func proposal() async throws -> ProposalFormModel {
            center.newProposal(in: try #require(center.accounts(with: .proposals).first), view: nil)
            await center.settle()
            guard case .proposal(let form)? = center.session?.content else { throw BookingFixture.Missing() }
            return form
        }
    }

    nonisolated private static let prefix = "ncmail-ws57-"

    private func live() async throws -> Live {
        let environment = ProcessInfo.processInfo.environment
        let server = try #require(environment["NCMAIL_LIVE_BOOKING"].flatMap(URL.init(string:)))
        let name = try #require(environment["NCMAIL_LIVE_USER"])
        let password = try #require(environment["NCMAIL_LIVE_PASSWORD"])
        let store = try MailStore.inMemory()
        let credentials = BasicCredentials(loginName: name, appPassword: password)
        let dav = DAVClient(server: server, credentials: credentials)
        let client = MailClient(server: server, credentials: credentials)
        let identity = ServerIdentity(serverURL: server, loginName: name)
        let loginId = try #require(try await store.ensureLogin(identity).id)
        let features = ServerFeatureCheck(store: store, client: client, loginId: loginId)
        let calendars = CalendarSync(
            store: store, client: dav, loginId: loginId, pendingWrites: { [] },
            snapshot: { await features.snapshot() })
        _ = try #require(await calendars.syncNow())
        let booking = BookingSync(
            store: store, client: client, server: server, loginId: loginId,
            snapshot: { await features.snapshot() }, refused: { _ = try? await features.note($0, from: $1) },
            calendarsChanged: { await calendars.wake() })
        let shell = CalendarShell(store: store)
        shell.catalog.watch([(AccountSession.identifier(server: identity.serverURL, loginName: name), identity)])
        var services = BookingServices(shell: shell)
        services.refresh = { _, list in
            await booking.refresh(list)
            return true
        }
        services.run = { _, command in await booking.run(command) }
        let center = BookingCenter(services: services) { $0 === shell.view }
        #expect(await waitUntil { center.offersAnything })
        #expect(await booking.refresh(.appointments))
        #expect(await booking.refresh(.proposals))
        let home = server.appending(path: "remote.php/dav/calendars/\(name)", directoryHint: .isDirectory)
        return Live(
            client: client, dav: dav, store: store, calendars: calendars, shell: shell, center: center,
            loginId: loginId, home: home, ownAddress: try #require(shell.catalog.logins.first?.addresses.first))
    }

    @Test("a schedule and two proposals from first to last")
    func everything() async throws {
        let live = try await live()
        let title = Self.prefix + UUID().uuidString.prefix(8).lowercased()
        do {
            try await appointments(live, title)
            try await proposals(live, title)
        } catch {
            try await cleanUp(live, title)
            throw error
        }
        try await cleanUp(live, title)
    }

    private func appointments(_ live: Live, _ title: String) async throws {
        let form = try await live.appointment(.new)
        form.draft.name = title
        form.draft.notes = "Made by a test"
        form.draft.location = "Room 1"
        form.draft.minutes = "45"
        form.draft.increment = 1_800
        form.draft.busyURIs = Array(form.otherCalendars.prefix(1).map(\.uri))
        form.draft.hours = WeeklyHours(zoneId: "America/New_York", days: [.monday: [.init(start: 600, end: 750)]])
        form.draft.before = 300
        form.draft.after = 600
        form.draft.notice = 3_600
        form.draft.dailyMaximum = "3"
        form.draft.firstDay = 1_830_000_000
        form.draft.lastDay = 1_840_000_000
        let sent = try #require(form.draft.settings(today: live.shell.clock.now))
        await form.save()
        #expect(form.failure == nil && form.isSaved)
        let stored = try #require(try await live.configs().first { $0.settings.name == title })
        #expect(stored.settings == sent)
        #expect(stored.token == form.saved?.token)
        #expect(live.center.links(loginId: live.loginId).contains { $0.name == title })

        // The page others would open.
        let page = try #require(live.center.links(loginId: live.loginId).first { $0.name == title }?.url)
        let (body, response) = try await URLSession.shared.data(from: page)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: body, as: UTF8.self).contains("calendar"))

        let edit = try await live.appointment(.existing(stored))
        #expect(!edit.hasChanges)
        edit.draft.dailyMaximum = ""
        edit.draft.visibility = .public
        edit.draft.lastDay = nil
        edit.draft.hours.add(to: .friday)
        await edit.save()
        #expect(edit.failure == nil)
        let changed = try #require(try await live.configs().first { $0.id == stored.id }).settings
        #expect(changed.dailyMax == nil && changed.visibility == .public && changed.end == nil)
        #expect(changed.start == sent.start && changed.length == 2_700)
        #expect(changed.availability?.slots[.monday] == sent.availability?.slots[.monday])
        #expect(changed.availability?.slots[.friday]?.count == 1)

        let doomed = try await live.appointment(.existing(try #require(edit.saved)))
        await doomed.delete()
        #expect(doomed.failure == nil && live.center.session == nil)
        #expect(try await live.configs().allSatisfy { $0.settings.name != title })
    }

    private func proposals(_ live: Live, _ title: String) async throws {
        let guest = try #require(ProcessInfo.processInfo.environment["NCMAIL_LIVE_GUEST"])
        let form = try await live.proposal()
        form.draft.title = title
        form.draft.location = "Kitchen"
        await form.add([.init(email: guest, name: "Guest")])
        form.setAttendance(.optional, of: form.draft.participants[0])
        let day = live.shell.clock.now.addingTimeInterval(40 * 86_400)
        form.addTime(day)
        form.addTime(day.addingTimeInterval(86_400))
        await form.save()
        #expect(form.failure == nil && form.page == .answers)
        let stored = try #require(try await live.proposals().first { $0.title == title })
        #expect(stored == form.proposal)
        #expect(stored.dates.count == 2 && stored.participants.map(\.address) == [guest])
        #expect(stored.participants.first?.attendance == .optional)

        form.edit()
        form.minutes = "50"
        form.moveTime(form.draft.dates[1].date, to: day.addingTimeInterval(2 * 86_400))
        await form.save()
        #expect(form.failure == nil)
        let changed = try #require(try await live.proposals().first { $0.id == stored.id })
        #expect(changed == form.proposal && changed.uuid == stored.uuid)
        #expect(changed.duration == 50 && changed.participants.map(\.id) == stored.participants.map(\.id))
        #expect(changed.dates.map(\.id) == stored.dates.map(\.id) && changed.dates[1] != stored.dates[1])
        await form.delete()
        #expect(form.failure == nil && live.center.session == nil)

        // The second one, with nobody but the login itself, becomes a meeting.
        let meeting = try await live.proposal()
        meeting.draft.title = title
        await meeting.add([.init(email: live.ownAddress, name: "Self")])
        meeting.addTime(day)
        await meeting.save()
        #expect(meeting.failure == nil)
        let date = try #require(meeting.proposal?.dates.first)
        await meeting.makeMeeting(at: date)
        #expect(meeting.failure == nil && live.center.session == nil)
        #expect(try await live.proposals().allSatisfy { $0.title != title })
        _ = await live.calendars.syncNow()
        let event = try #require(try await objects(live, title).first { $0.summary == title })
        #expect(event.firstStart == Int64(date.date.timeIntervalSince1970))
        #expect(event.uid == meeting.proposal?.uuid)
    }

    private func objects(_ live: Live, _ title: String) async throws -> [CalendarObjectRecord] {
        try await live.store.calendarObjects(overlapping: 0..<4_000_000_000)
            .filter { $0.summary?.contains(title) == true }
    }

    // MARK: - Leaving nothing behind

    private func cleanUp(_ live: Live, _ title: String) async throws {
        for config in try await live.configs() where config.settings.name == title {
            _ = try await live.client.delete(.deleteAppointmentConfig(id: config.id))
        }
        for proposal in try await live.proposals() where proposal.title == title {
            guard let id = proposal.id else { continue }
            _ = try await live.client.post(.deleteProposal, body: DeleteProposalRequest(id: id))
        }
        _ = await live.calendars.syncNow()
        for object in try await objects(live, title) {
            let calendar = try #require(try await live.store.calendar(id: object.calendarId))
            let url =
                object.href.contains("/")
                ? live.dav.resolve(href: object.href)
                : live.dav.resolve(href: calendar.url).appending(path: object.href)
            try await live.dav.delete(url)
        }
        let inbox = live.home.appending(path: "inbox", directoryHint: .isDirectory)
        for url in try await scheduled(live, inbox, title) { try await live.dav.delete(url) }
        #expect(try await scheduled(live, inbox, title).isEmpty)
        let bin = try #require(try await live.dav.calendarHome(live.home).trashBin)
        for object in try await live.dav.trashedObjects(in: bin) where object.calendarData.contains(title) {
            try await live.dav.delete(object.url)
        }
        #expect(try await !live.dav.trashedObjects(in: bin).contains { $0.calendarData.contains(title) })
        #expect(try await live.configs().allSatisfy { $0.settings.name != title })
    }

    /// What the scheduling left in the inbox about this title.
    private func scheduled(_ live: Live, _ inbox: URL, _ title: String) async throws -> [URL] {
        let hrefs = try await live.dav.propfind(inbox, depth: .one, properties: [.getetag]).map(\.href)
            .filter { $0.hasSuffix(".ics") }
        guard !hrefs.isEmpty else { return [] }
        return try await live.dav.calendarMultiget(inbox, hrefs: hrefs)
            .filter { $0.calendarData?.contains(title) == true }.map { live.dav.resolve(href: $0.href) }
    }
}
