// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import NCMailTestSupport
import Testing

@testable import NCMailNet

/// Every calendar DAV call against what the server really answered. The recorder's scratch
/// calendars are renamed on every run, so nothing here asserts on their names.
@Suite("Calendar DAV calls against recorded answers")
struct DAVCalendarTests {
    private let transport = FakeTransport()
    private let client: DAVClient
    private let home: URL
    private let calendar: URL
    private let bin: CalendarTrashBin

    init() throws {
        let server = try #require(URL(string: "https://cloud.example.com"))
        client = DAVClient(
            server: server,
            credentials: BasicCredentials(loginName: "user", appPassword: "secret"),
            transport: transport
        )
        home = server.appending(path: "remote.php/dav/calendars/user/")
        calendar = home.appending(path: "work/")
        bin = CalendarTrashBin(url: home.appending(path: "trashbin/"), retention: nil)
    }

    private func sentRequest() async throws -> (request: URLRequest, body: String) {
        let request = try #require(await transport.requests.last)
        return (request, String(decoding: request.httpBody ?? Data(), as: UTF8.self))
    }

    // MARK: - Home

    private func recordedHome() async throws -> CalendarHome {
        await transport.stub(
            .propfind && .header("X-NC-CalDAV-Webcal-Caching", "On"),
            with: try .fixture("dav-calendar-home-ws46.xml", status: 207))
        await transport.stub(
            .propfind && .header("X-NC-CalDAV-Webcal-Caching", "Off"),
            with: try .fixture("dav-calendar-home-subscriptions-ws46.xml", status: 207))
        return try await client.calendarHome(home)
    }

    @Test func theHomeSortsItsCollectionsByKind() async throws {
        let home = try await recordedHome()
        #expect(home.scheduleInbox?.path() == "/remote.php/dav/calendars/user/inbox/")
        #expect(home.scheduleOutbox?.path() == "/remote.php/dav/calendars/user/outbox/")
        #expect(home.trashBin?.url.path() == "/remote.php/dav/calendars/user/trashbin/")
        #expect(home.trashBin?.retention == .seconds(30 * 24 * 3600))
        #expect(home.calendars.contains { $0.displayName == "WS46 A" })
        #expect(!home.calendars.contains { $0.displayName == "WS46 B" })
        let deleted = try #require(home.deletedCalendars.first { $0.displayName == "WS46 B" })
        #expect(deleted.deletedAt != nil)
        #expect(await transport.requests.allSatisfy { $0.value(forHTTPHeaderField: "Depth") == "1" })
    }

    @Test func aCalendarWithEverythingSetReadsEverything() async throws {
        let calendar = try #require(try await recordedHome().calendars.first { $0.displayName == "WS46 A" })
        #expect(calendar.syncToken?.hasPrefix("http://sabre.io/ns/sync/") == true)
        #expect(calendar.color == "#0082c9")
        #expect(calendar.order == 7)
        #expect(calendar.isEnabled == false)
        #expect(calendar.isTransparent == true)
        #expect(calendar.timeZone?.contains("TZID:Europe/Berlin") == true)
        #expect(calendar.components == ["VEVENT", "VTODO"])
        #expect(calendar.ownerPrincipal == "principals/users/user")
        #expect(calendar.canWrite == true)
        #expect(calendar.canBeShared == true)
        #expect(calendar.canBePublished == true)
        #expect(calendar.publishURL?.path().contains("/public-calendars/") == true)
        #expect(calendar.defaultAlarmPartDay == -900)
        #expect(calendar.defaultAlarmFullDay == 32400)
        #expect(calendar.isMuted == true)
        #expect(!calendar.isSubscription)
    }

    /// The recorded calendar is published, which makes the server list the owner among the
    /// sharees.
    @Test func sharesCarryAccessAndLeaveOutTheOwner() async throws {
        let recorded = String(decoding: try FixtureBytes.data("dav-calendar-home-ws46.xml"), as: UTF8.self)
        #expect(recorded.contains("principal:principals/users/user<"))
        let calendar = try #require(try await recordedHome().calendars.first { $0.displayName == "WS46 A" })
        let shares = try #require(calendar.shares)
        #expect(shares.count == 2)
        #expect(shares.allSatisfy { $0.kind == .user && $0.displayName?.isEmpty == false })
        #expect(shares.map(\.canWrite) == [false, true])
        #expect(!shares.contains { $0.principal.hasSuffix("/user") })
    }

    @Test func aMissingPropertyIsNilAndAnEmptyOneIsNot() async throws {
        let calendar = try #require(try await recordedHome().calendars.first { $0.url.path().hasSuffix("/personal/") })
        // 404 in the answer.
        #expect(calendar.isEnabled == nil)
        #expect(calendar.color == nil)
        #expect(calendar.timeZone == nil)
        #expect(calendar.publishURL == nil)
        #expect(calendar.defaultAlarmPartDay == nil)
        // 200 and empty.
        #expect(calendar.isMuted == false)
        #expect(calendar.shares != nil)
        #expect(calendar.isTransparent == false)
    }

    @Test func aSubscriptionHasBothItsTokenAndItsSource() async throws {
        let subscription = try #require(
            try await recordedHome().calendars.first { $0.displayName == "WS46 Subscription" })
        #expect(subscription.isSubscription)
        #expect(subscription.source == URL(string: "https://holidays.example.org/ws46.ics"))
        #expect(subscription.syncToken != nil)
        #expect(subscription.canWrite == false)
        #expect(subscription.shares == nil)
        #expect(subscription.canBeShared == nil)
    }

    @Test func theBirthdayCalendarIsReadOnlyThroughItsPrivileges() async throws {
        let birthdays = try #require(
            try await recordedHome().calendars.first { $0.url.path().hasSuffix("/contact_birthdays/") })
        #expect(birthdays.canWrite == false)
        #expect(birthdays.canBeShared == false)
    }

    /// What lies inside a calendar needs the header too, or a subscription refuses to sync.
    @Test func webcalCachingIsSentInsideCalendarsOnly() async throws {
        await transport.stub(.any, with: try .fixture("dav-sync-initial.xml", status: 207))
        _ = try await client.syncCollection(calendar, token: nil)
        #expect(try await sentRequest().request.value(forHTTPHeaderField: "X-NC-CalDAV-Webcal-Caching") == "On")
        _ = try await client.propfind(home, depth: .one, properties: [.displayname])
        #expect(try await sentRequest().request.value(forHTTPHeaderField: "X-NC-CalDAV-Webcal-Caching") == nil)
    }

    // MARK: - Objects

    @Test func creatingNeverOverwrites() async throws {
        await transport.stubSequence(
            .method("PUT"),
            [
                try .recordedHeaders("dav-object-create-ws46.txt"),
                try .fixture("dav-error-object-exists-ws46.xml", status: 412),
            ])
        let object = calendar.appending(path: "new.ics")
        let etag = try await client.put(object, data: Data(), contentType: "text/calendar", createOnly: true)
        #expect(etag?.hasPrefix("\"") == true)
        #expect(try await sentRequest().request.value(forHTTPHeaderField: "If-None-Match") == "*")
        await #expect {
            _ = try await client.put(object, data: Data(), contentType: "text/calendar", createOnly: true)
        } throws: {
            guard case DAVError.preconditionFailed = $0 else { return false }
            return true
        }
    }

    @Test func moveNamesItsDestinationAndRefusesToOverwrite() async throws {
        await transport.stub(.method("MOVE"), with: try .recordedHeaders("dav-object-move-ws46.txt"))
        let destination = home.appending(path: "other/one.ics")
        try await client.move(calendar.appending(path: "one.ics"), to: destination)
        let request = try await sentRequest().request
        #expect(request.value(forHTTPHeaderField: "Destination") == destination.absoluteString)
        #expect(request.value(forHTTPHeaderField: "Overwrite") == "F")
    }

    // MARK: - Collections

    @Test func createSendsComponentsAndTheAppleNamespace() async throws {
        await transport.stub(.mkcol, with: try .recordedHeaders("dav-calendar-create-ws46.txt"))
        try await client.createCalendar(
            calendar, name: "Work & play", color: "#0082c9", components: ["VEVENT", "VTODO"], order: 3)
        let body = try await sentRequest().body
        #expect(body.contains("<d:resourcetype><d:collection/><cal:calendar/></d:resourcetype>"))
        #expect(body.contains("<d:displayname>Work &amp; play</d:displayname>"))
        #expect(body.contains(#"<cal:comp name="VEVENT"></cal:comp><cal:comp name="VTODO"></cal:comp>"#))
        #expect(body.contains(#"xmlns:ic="http://apple.com/ns/ical/""#))
        #expect(body.contains("<ic:calendar-color>#0082c9</ic:calendar-color>"))
        #expect(body.contains("<ic:calendar-order>3</ic:calendar-order>"))
    }

    @Test func subscribeSendsTheSourceAsAnHref() async throws {
        await transport.stub(.mkcol, with: try .recordedHeaders("dav-calendar-subscribe-ws46.txt"))
        let source = try #require(URL(string: "https://holidays.example.org/a.ics?x=1&y=2"))
        try await client.subscribe(calendar, name: "Holidays", color: nil, source: source)
        let body = try await sentRequest().body
        #expect(body.contains("<cs:subscribed/>"))
        #expect(body.contains("<cs:source><d:href>https://holidays.example.org/a.ics?x=1&amp;y=2</d:href></cs:source>"))
    }

    @Test func structuredPropertiesAreWrittenAsElements() async throws {
        await transport.stub(.proppatch, with: try .fixture("dav-calendar-proppatch-ws46.xml", status: 207))
        try await client.proppatch(calendar, set: [.transparent(true), .calendarEnabled(false), .muted(true)])
        let body = try await sentRequest().body
        #expect(body.contains("<cal:schedule-calendar-transp><cal:transparent></cal:transparent>"))
        #expect(body.contains("<oc:calendar-enabled>0</oc:calendar-enabled>"))
        #expect(body.contains("<nc:disable-alarm-notifications>1</nc:disable-alarm-notifications>"))
    }

    @Test func shareAndUnshare() async throws {
        await transport.stubSequence(
            .method("POST"),
            [
                try .recordedHeaders("dav-calendar-share-ws46.txt"),
                try .recordedHeaders("dav-calendar-unshare-ws46.txt"),
            ])
        try await client.share(calendar, with: "principal:principals/users/alice", readOnly: true)
        try await client.unshare(calendar, from: "principal:principals/users/alice")
        let (request, body) = try await sentRequest()
        #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/xml") == true)
        #expect(body.contains("<o:remove><d:href>principal:principals/users/alice</d:href></o:remove>"))
    }

    /// The POST answers 202 and nothing else, so the address takes a second request.
    @Test func oneCalendarSaysWhoItIsSharedWith() async throws {
        await transport.stubSequence(
            .propfind && .depth("0"),
            [
                try .fixture("dav-calendar-state-private-ws55.xml", status: 207),
                try .fixture("dav-calendar-state-read-ws55.xml", status: 207),
                try .fixture("dav-calendar-state-edit-ws55.xml", status: 207),
                try .fixture("dav-calendar-state-published-ws55.xml", status: 207),
            ])
        let alone = try await client.calendar(at: calendar)
        #expect(alone.shares == [] && alone.publishURL == nil && alone.canBeShared == true)
        #expect(try await client.calendar(at: calendar).shares?.map(\.canWrite) == [false])
        #expect(try await client.calendar(at: calendar).shares?.map(\.canWrite) == [true])
        // The owner is in the server's list once it is published, and never in ours.
        let published = try await client.calendar(at: calendar)
        #expect(published.shares?.map(\.principal) == ["principal:principals/users/alice"])
        #expect(published.publishURL?.path().contains("/public-calendars/") == true)
    }

    @Test func publishReturnsThePublicAddress() async throws {
        await transport.stubSequence(
            .method("POST"),
            [
                try .recordedHeaders("dav-calendar-publish-ws46.txt"),
                try .recordedHeaders("dav-calendar-unpublish-ws46.txt"),
            ])
        await transport.stub(.propfind, with: try .fixture("dav-calendar-publish-url-ws46.xml", status: 207))
        let published = try await client.publish(calendar)
        #expect(published.path().hasPrefix("/remote.php/dav/public-calendars/"))
        try await client.unpublish(calendar)
        #expect(try await sentRequest().body.contains("<cs:unpublish-calendar "))
    }

    @Test func birthdayCalendarIsSwitchedOnFromTheHome() async throws {
        await transport.stub(.method("POST"), with: try .recordedHeaders("dav-birthday-enable-ws46.txt"))
        try await client.enableBirthdayCalendar(in: home)
        let (request, body) = try await sentRequest()
        #expect(request.url == home)
        #expect(body.contains("<nc:enable-birthday-calendar "))
    }

    // MARK: - Trash

    @Test func trashedObjectsAreListedByReport() async throws {
        await transport.stub(
            .report && .pathSuffix("/trashbin/objects"), with: try .fixture("dav-trash-objects-ws46.xml", status: 207))
        let objects = try await client.trashedObjects(in: bin)
        let object = try #require(objects.first { $0.calendarData.contains("WS46 fixture event") })
        #expect(object.url.path().contains("/trashbin/objects/"))
        #expect(object.calendarURI.isEmpty == false)
        #expect(object.sourceCalendarURI == object.calendarURI)
        #expect(object.ownerPrincipal == "principals/users/user")
        #expect(object.deletedAt != nil)
        #expect(object.delegator == nil)
        #expect(try await sentRequest().request.value(forHTTPHeaderField: "Depth") == "1")
    }

    @Test func restoreMovesOutOfTheTrash() async throws {
        await transport.stubSequence(
            .method("MOVE"),
            [
                try .recordedHeaders("dav-trash-restore-ws46.txt"),
                try .recordedHeaders("dav-calendar-restore-ws46.txt"),
            ])
        for url in [bin.url.appending(path: "objects/65.ics"), calendar] {
            try await client.restore(url, from: bin)
            let request = try await sentRequest().request
            #expect(request.url == url)
            #expect(
                request.value(forHTTPHeaderField: "Destination")
                    == "https://cloud.example.com/remote.php/dav/calendars/user/trashbin/restore/file")
        }
    }

    @Test func onlyAPermanentDeleteSkipsTheTrash() async throws {
        await transport.stubSequence(
            .method("DELETE"),
            [
                try .recordedHeaders("dav-trash-delete-ws46.txt"),
                try .recordedHeaders("dav-calendar-delete-permanently-ws46.txt"),
            ])
        try await client.delete(calendar)
        #expect(try await sentRequest().request.value(forHTTPHeaderField: "X-NC-CalDAV-No-Trashbin") == nil)
        try await client.delete(calendar, permanently: true)
        #expect(try await sentRequest().request.value(forHTTPHeaderField: "X-NC-CalDAV-No-Trashbin") == "1")
    }

    // MARK: - Principals

    @Test func ownPrincipalKnowsItsAddressesAndCollections() async throws {
        await transport.stub(.propfind, with: try .fixture("dav-principal-ws46.xml", status: 207))
        let principal = try await client.principal(client.davRoot.appending(path: "principals/users/user/"))
        #expect(principal.sharee == "principal:principals/users/user")
        #expect(principal.kind == .individual)
        // The set also holds the principal's own path, which is no email address.
        #expect(principal.addresses.count == 1)
        #expect(principal.addresses.first == principal.email)
        #expect(principal.scheduleOutbox?.path() == "/remote.php/dav/calendars/user/outbox/")
        #expect(principal.defaultCalendar?.path() == "/remote.php/dav/calendars/user/personal/")
        #expect(principal.room == nil)
    }

    @Test func searchMatchesNameOrAddress() async throws {
        await transport.stub(.report, with: try .fixture("dav-principal-search-ws46.xml", status: 207))
        let found = try await client.searchPrincipals(matching: "a<b")
        let person = try #require(found.first)
        #expect(person.sharee.hasPrefix("principal:principals/users/"))
        #expect(person.displayName?.isEmpty == false)
        // Someone else's calendar home is not disclosed.
        #expect(person.calendarHome == nil)
        let (request, body) = try await sentRequest()
        #expect(request.url?.path() == "/remote.php/dav/")
        #expect(body.contains(#"test="anyof""#))
        #expect(body.contains("<d:prop><d:displayname/><s:email-address/></d:prop><d:match>a&lt;b</d:match>"))
        #expect(body.contains("<d:apply-to-principal-collection-set/>"))
    }

    /// The development server has no rooms: these answers are real and empty.
    @Test func roomsAreSearchedByEveryCriterionOrListedWhole() async throws {
        await transport.stub(.report, with: try .fixture("dav-room-search-ws46.xml", status: 207))
        await transport.stub(.propfind, with: try .fixture("dav-principal-rooms-ws46.xml", status: 207))
        let search = RoomSearch(minimumCapacity: 4, features: ["PHONE", "WHITEBOARD"])
        #expect(try await client.searchRooms(search).isEmpty)
        let body = try await sentRequest().body
        #expect(body.contains(#"test="allof""#))
        #expect(body.contains("<nc:room-seating-capacity/></d:prop><d:match>4</d:match>"))
        #expect(body.contains("<nc:room-features/></d:prop><d:match>PHONE,WHITEBOARD</d:match>"))
        // The collection lists itself, which is not a room.
        #expect(try await client.searchRooms(RoomSearch()).isEmpty)
        #expect(try await sentRequest().request.url?.path() == "/remote.php/dav/principals/calendar-rooms/")
    }

    // MARK: - Delegation

    @Test func delegatesComeFromBothGroups() async throws {
        await transport.stub(
            .pathSuffix("calendar-proxy-write"), with: try .fixture("dav-delegates-ws46.xml", status: 207))
        // Nobody may only read: the group's property is a 200 with nothing in it.
        let empty = String(decoding: try FixtureBytes.data("dav-delegates-ws46.xml"), as: UTF8.self)
            .replacing(/<d:group-member-set>.*<\/d:group-member-set>/, with: "<d:group-member-set/>")
        await transport.stub(
            .pathSuffix("calendar-proxy-read"),
            with: NCMailTestSupport.StubResponse(status: 207, body: Data(empty.utf8)))
        let delegates = try await client.delegates(of: client.davRoot.appending(path: "principals/users/user/"))
        #expect(delegates.writers.count == 1)
        #expect(delegates.writers.first?.path().hasPrefix("/remote.php/dav/principals/users/") == true)
        #expect(delegates.readers.isEmpty)
    }

    @Test func settingDelegatesReplacesTheGroup() async throws {
        await transport.stubSequence(
            .proppatch,
            [
                try .fixture("dav-delegates-set-ws46.xml", status: 207),
                try .fixture("dav-delegates-cleared-ws46.xml", status: 207),
            ])
        let me = client.davRoot.appending(path: "principals/users/user/")
        let alice = client.davRoot.appending(path: "principals/users/alice/")
        try await client.setDelegates([alice], of: me, access: .write)
        let (request, body) = try await sentRequest()
        #expect(request.url?.path().contains("/calendar-proxy-write") == true)
        #expect(
            body.contains(
                "<d:group-member-set><d:href>/remote.php/dav/principals/users/alice/</d:href></d:group-member-set>"))
        try await client.setDelegates([], of: me, access: .write)
        #expect(try await sentRequest().body.contains("<d:group-member-set></d:group-member-set>"))
    }

    /// The membership also lists ordinary groups, which are nobody's calendars.
    @Test func delegatorsAreReadFromTheMembership() async throws {
        await transport.stub(.propfind, with: try .fixture("dav-delegators-ws46.xml", status: 207))
        let delegators = try await client.delegators(of: client.davRoot.appending(path: "principals/users/user/"))
        let delegator = try #require(delegators.first)
        #expect(delegators.count == 1)
        #expect(delegator.access == .write)
        #expect(delegator.principal.path() == "/remote.php/dav/principals/users/alice/")
    }

    @Test func someoneElsesDelegatorsAreForbidden() async throws {
        await transport.stub(.propfind, with: try .fixture("dav-delegators-forbidden-ws46.xml", status: 207))
        await #expect(throws: DAVError.self) {
            _ = try await client.delegators(of: client.davRoot.appending(path: "principals/users/alice/"))
        }
    }

    @Test func workingHoursAreAPropertyOfTheInbox() async throws {
        await transport.stubSequence(
            .propfind,
            [
                try .fixture("dav-working-hours-ws60.xml", status: 207),
                try .fixture("dav-working-hours-none-ws60.xml", status: 207),
            ])
        let hours = try #require(try await client.workingHours(inbox: home.appending(path: "inbox/")))
        #expect(hours.timezoneId == "Europe/Berlin")
        #expect(AppointmentAvailability.Weekday.allCases.map { hours.slots[$0]?.count } == [2, 2, 2, 2, 1, 0, 0])
        // 08:30 to 13:00 in Berlin, on the Monday the page wrote them on.
        #expect(hours.slots[.friday] == [.init(start: 1_799_652_600, end: 1_799_668_800)])
        #expect(try await sentRequest().1.contains("calendar-availability"))
        #expect(try await client.workingHours(inbox: home.appending(path: "inbox/")) == nil)
    }

    // MARK: - Free/busy

    @Test func everyAttendeeHasAStatusOfTheirOwn() async throws {
        await transport.stub(.method("POST"), with: try .fixture("dav-freebusy-ws46.xml"))
        let answers = try await client.freeBusy(
            outbox: home.appending(path: "outbox/"),
            organizer: "user@example.com",
            attendees: ["user@example.com", "nobody@unknown.example"],
            from: Date(timeIntervalSince1970: 1_799_884_800),
            to: Date(timeIntervalSince1970: 1_799_971_200)
        )
        #expect(answers.count == 2)
        #expect(answers.first?.isKnown == true)
        #expect(answers.first?.calendarData?.contains("FREEBUSY:20270114T090000Z/20270114T100000Z") == true)
        let unknown = try #require(answers.last)
        #expect(unknown.address == "nobody@unknown.example")
        #expect(unknown.status.hasPrefix("3.7"))
        #expect(!unknown.isKnown)

        let (request, body) = try await sentRequest()
        #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("text/calendar") == true)
        #expect(body.contains("METHOD:REQUEST\r\n"))
        #expect(body.contains("DTSTART:20270114T000000Z\r\nDTEND:20270115T000000Z\r\n"))
        #expect(body.contains("ORGANIZER:mailto:user@example.com\r\n"))
        #expect(body.contains("ATTENDEE:mailto:nobody@unknown.example\r\n"))
    }
}

extension NCMailTestSupport.StubResponse {
    /// A recorded answer that is all headers: status line, ETag, an empty body.
    static func recordedHeaders(_ name: String) throws -> NCMailTestSupport.StubResponse {
        let lines = String(decoding: try FixtureBytes.data(name), as: UTF8.self).split(separator: "\n")
        let status = try #require(lines.first?.split(separator: " ").dropFirst().first.flatMap { Int($0) })
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return NCMailTestSupport.StubResponse(status: status, body: Data(), headers: headers)
    }
}
