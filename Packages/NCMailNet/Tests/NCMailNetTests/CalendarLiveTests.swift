// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import Testing

@testable import NCMailNet

/// Every calendar call once against a real server, with what it made removed again:
///
/// ```
/// NCMAIL_LIVE_CALENDAR=http://nextcloud.local NCMAIL_LIVE_USER=… NCMAIL_LIVE_PASSWORD=… \
///   NCMAIL_LIVE_SHAREE=alice swift test --filter CalendarLiveTests
/// ```
///
/// The login needs an email address. It spends three of the ten calendars and one of the ten
/// appointments the server lets a user create per hour and per twenty minutes. Email goes to
/// the login's own address and nowhere else.
@Suite("Calendar calls against a live server", .serialized)
struct CalendarLiveTests {
    private static let environment = ProcessInfo.processInfo.environment

    private struct Login {
        let dav: DAVClient
        let mail: MailClient
        let me: CalendarPrincipal
        let home: URL
        let sharee: URL

        init() async throws {
            let environment = CalendarLiveTests.environment
            let server = try #require(environment["NCMAIL_LIVE_CALENDAR"].flatMap { URL(string: $0) })
            let credentials = BasicCredentials(
                loginName: try #require(environment["NCMAIL_LIVE_USER"]),
                appPassword: try #require(environment["NCMAIL_LIVE_PASSWORD"]))
            dav = DAVClient(server: server, credentials: credentials)
            mail = MailClient(server: server, credentials: credentials)
            me = try await dav.principal(dav.currentUserPrincipal())
            home = try #require(me.calendarHome)
            let name = try #require(environment["NCMAIL_LIVE_SHAREE"])
            sharee = try #require(
                try await dav.searchPrincipals(matching: name).first { $0.url.lastPathComponent == name }?.url)
        }
    }

    private static func event(_ uid: String, summary: String = "WS46 live") -> Data {
        Data(
            """
            BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//WS46//EN\r\nBEGIN:VEVENT\r\nUID:\(uid)\r
            DTSTAMP:20261224T100000Z\r\nDTSTART:20270114T090000Z\r\nDTEND:20270114T100000Z\r
            SUMMARY:\(summary)\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n
            """.utf8)
    }

    @Test(.enabled(if: environment["NCMAIL_LIVE_CALENDAR"] != nil))
    func calendarsObjectsAndTrash() async throws {
        let login = try await Login()
        let (dav, home) = (login.dav, login.home)
        let run = UUID().uuidString.prefix(8).lowercased()
        let first = home.appending(path: "ncmail-ws46-\(run)-a/")
        let second = home.appending(path: "ncmail-ws46-\(run)-b/")
        let feed = home.appending(path: "ncmail-ws46-\(run)-s/")
        do {
            try await calendarsObjectsAndTrash(login, first: first, second: second, feed: feed)
        } catch {
            for url in [first, second, feed] { try? await dav.delete(url, permanently: true) }
            throw error
        }
        for url in [first, second, feed] { try await dav.delete(url, permanently: true) }
        let left = try await dav.calendarHome(home)
        #expect(!(left.calendars + left.deletedCalendars).contains { $0.url.path().contains("ncmail-ws46-\(run)") })
    }

    private func calendarsObjectsAndTrash(_ login: Login, first: URL, second: URL, feed: URL) async throws {
        let (dav, home) = (login.dav, login.home)
        try await dav.createCalendar(first, name: "A", color: "#0082c9", components: ["VEVENT"], order: 3)
        try await dav.createCalendar(second, name: "B", color: nil, components: ["VEVENT", "VTODO"])
        let source = try #require(URL(string: "https://holidays.example.org/ws46.ics"))
        try await dav.subscribe(feed, name: "S", color: "#dd2200", source: source)
        try await dav.proppatch(feed, set: [.calendarEnabled(false)])
        try await dav.proppatch(
            first,
            set: [
                .transparent(true), .muted(true), .calendarEnabled(false),
                .init(.defaultAlarmPartDay, "-900"), .init(.defaultAlarmFullDay, "32400"),
            ])
        let sharee = "principal:principals/users/" + login.sharee.lastPathComponent
        try await dav.share(first, with: sharee, readOnly: true)
        let published = try await dav.publish(first)

        var listing = try await dav.calendarHome(home)
        let calendar = try #require(listing.calendars.first { $0.url == first })
        #expect(calendar.color == "#0082c9" && calendar.order == 3 && calendar.components == ["VEVENT"])
        #expect(calendar.isTransparent == true && calendar.isMuted == true && calendar.isEnabled == false)
        #expect(calendar.defaultAlarmPartDay == -900 && calendar.defaultAlarmFullDay == 32400)
        #expect(calendar.shares?.map(\.principal) == [sharee])
        #expect(calendar.publishURL == published)
        let subscription = try #require(listing.calendars.first { $0.url == feed })
        #expect(subscription.source == source && subscription.isEnabled == false && subscription.canWrite == false)

        _ = try await login.mail.post(
            .emailPublicCalendarLink,
            body: PublicCalendarLinkRequest(
                recipient: try #require(login.me.email), token: published.lastPathComponent))
        try await dav.unpublish(first)
        try await dav.unshare(first, from: sharee)
        listing = try await dav.calendarHome(home)
        let closed = try #require(listing.calendars.first { $0.url == first })
        #expect(closed.publishURL == nil && closed.shares == [])

        // Objects: create once only, move, trash, restore, remove for good.
        let uid = UUID().uuidString
        let object = first.appending(path: "one.ics")
        let type = "text/calendar; charset=utf-8"
        try await dav.put(object, data: Self.event(uid), contentType: type, createOnly: true)
        await #expect(throws: DAVError.self) {
            try await dav.put(object, data: Self.event(uid), contentType: type, createOnly: true)
        }
        let moved = second.appending(path: "one.ics")
        try await dav.move(object, to: moved)
        #expect(try await dav.syncCollection(second, token: nil).changed.count == 1)
        let bin = try #require(listing.trashBin)
        try await dav.delete(moved)
        let trashed = try #require(try await dav.trashedObjects(in: bin).first { $0.calendarData.contains(uid) })
        try await dav.restore(trashed.url, from: bin)
        #expect(try await dav.syncCollection(second, token: nil).changed.count == 1)
        try await dav.delete(moved)
        try await dav.delete(trashed.url)
        #expect(try await !dav.trashedObjects(in: bin).contains { $0.calendarData.contains(uid) })

        // A calendar goes to the trash and comes back.
        try await dav.delete(second)
        #expect(try await dav.calendarHome(home).deletedCalendars.contains { $0.url == second })
        try await dav.restore(second, from: bin)
        #expect(try await dav.calendarHome(home).calendars.contains { $0.url == second })

        // Free/busy sees the busy event once the calendar counts again.
        try await dav.put(object, data: Self.event(UUID().uuidString), contentType: type, createOnly: true)
        try await dav.proppatch(first, set: [.transparent(false)])
        let address = try #require(login.me.addresses.first)
        let answers = try await dav.freeBusy(
            outbox: try #require(listing.scheduleOutbox),
            organizer: address,
            attendees: [address, "nobody@unknown.example"],
            from: Date(timeIntervalSince1970: 1_799_884_800),
            to: Date(timeIntervalSince1970: 1_799_971_200))
        #expect(answers.map(\.isKnown) == [true, false])
        #expect(answers.first?.calendarData?.contains("20270114T090000Z") == true)
    }

    @Test(.enabled(if: environment["NCMAIL_LIVE_CALENDAR"] != nil))
    func principalsAndDelegation() async throws {
        let login = try await Login()
        let dav = login.dav
        // Regenerates it when it is on already.
        try await dav.enableBirthdayCalendar(in: login.home)
        #expect(
            try await dav.calendarHome(login.home).calendars.contains { $0.url.path().contains("/contact_birthdays/") })

        #expect(try await dav.allPrincipals(.rooms).allSatisfy { $0.kind == .room })
        #expect(try await dav.allPrincipals(.resources).allSatisfy { $0.kind == .resource })
        #expect(try await dav.searchRooms(RoomSearch(minimumCapacity: 1)).allSatisfy { $0.kind == .room })

        let before = try await dav.delegates(of: login.me.url)
        try #require(before.readers.isEmpty, "a login that delegates already is left alone")
        try await dav.setDelegates([login.sharee], of: login.me.url, access: .read)
        let during = try await dav.delegates(of: login.me.url)
        try await dav.setDelegates([], of: login.me.url, access: .read)
        #expect(during.readers.map { $0.path() } == [login.sharee.path()])
        #expect(try await dav.delegates(of: login.me.url) == before)
        _ = try await dav.delegators(of: login.me.url)
    }

    @Test(.enabled(if: environment["NCMAIL_LIVE_CALENDAR"] != nil))
    func calendarAppAndServer() async throws {
        let login = try await Login()
        let mail = login.mail
        let snapshot = try await mail.serverSnapshot()
        #expect(ServerFeature.appointments.isAvailable(on: snapshot))
        // The one setting whose write changes nothing is not ours to offer, so this is a value
        // the server refuses: the route answers and nothing is saved.
        await #expect {
            _ = try await mail.post(.saveCalendarSetting(.slotDuration), body: CalendarSettingRequest(value: "never"))
        } throws: {
            guard case MailError.server(status: 422, _) = $0 else { return false }
            return true
        }

        var settings = AppointmentSettings(
            name: "WS46 live",
            targetCalendarUri: "personal",
            availability: AppointmentAvailability(timezoneId: "Europe/Berlin", slots: [:]),
            length: 1800,
            increment: 900)
        let created = try await mail.post(.createAppointmentConfig, body: settings).data
        settings.name = "WS46 live, renamed"
        let updated = try await mail.put(.updateAppointmentConfig(id: created.id), body: settings).data
        let listed = try await mail.get(.appointmentConfigs).data
        _ = try await mail.delete(.deleteAppointmentConfig(id: created.id))
        #expect(updated.settings.name == settings.name)
        #expect(listed.contains(updated))

        let address = try #require(login.me.email)
        var proposal = MeetingProposal(
            title: "WS46 live",
            duration: 30,
            participants: [.init(name: nil, address: address, realm: .internal)],
            dates: [.init(date: Date(timeIntervalSince1970: 1_799_917_200))])
        proposal = try await mail.post(.createProposal, body: ProposalRequest(proposal))
        let id = try #require(proposal.id)
        proposal.title = "WS46 live, renamed"
        proposal.dates.append(.init(date: Date(timeIntervalSince1970: 1_800_003_600)))
        let modified = try await mail.post(.modifyProposal, body: ProposalRequest(proposal))
        #expect(modified.uuid == proposal.uuid && modified.dates.count == 2)
        #expect(modified.dates.first?.id == proposal.dates.first?.id)
        #expect(try await mail.post(.proposals).contains(modified))
        _ = try await mail.post(.deleteProposal, body: DeleteProposalRequest(id: id))

        // Converting deletes the proposal and leaves a meeting with its uuid.
        let second = try await mail.post(.createProposal, body: ProposalRequest(withoutIdentity(modified)))
        _ = try await mail.post(
            .convertProposal,
            body: ConvertProposalRequest(
                proposalId: try #require(second.id), dateId: try #require(second.dates.first?.id),
                timezone: "Europe/Berlin", attendancePreset: false))
        let listing = try await login.dav.calendarHome(login.home)
        let primary = try #require(login.me.defaultCalendar)
        let uuid = try #require(second.uuid)
        let changes = try await login.dav.syncCollection(primary, token: nil)
        let meetings = try await login.dav.calendarMultiget(primary, hrefs: changes.changed.map(\.href))
            .filter { $0.calendarData?.contains(uuid) == true }
        #expect(meetings.count == 1)
        for meeting in meetings { try await login.dav.delete(login.dav.resolve(href: meeting.href), permanently: true) }
        // Also the invitations to ourselves, and what the proposals had blocked in the calendar,
        // now in the trash.
        let invitations = try await login.dav.report(
            try #require(listing.scheduleInbox), body: DAVRequestBody.calendarQuery([.calendarData]), depth: .one)
        for invitation in invitations.responses where invitation.calendarData?.contains("WS46 live") == true {
            try await login.dav.delete(login.dav.resolve(href: invitation.href))
        }
        for object in try await login.dav.trashedObjects(in: try #require(listing.trashBin))
        where object.calendarData.contains("WS46 live") {
            try await login.dav.delete(object.url)
        }

        if !ServerFeature.talk.isAvailable(on: snapshot) {
            await #expect(throws: MailError.self) { _ = try await mail.get(.talkRooms) }
        }
    }

    private func withoutIdentity(_ proposal: MeetingProposal) -> MeetingProposal {
        MeetingProposal(
            title: proposal.title,
            duration: proposal.duration,
            participants: proposal.participants.map { .init(name: $0.name, address: $0.address, realm: $0.realm) },
            dates: proposal.dates.map { .init(date: $0.date) })
    }
}
