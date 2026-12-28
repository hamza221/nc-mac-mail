// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Synchronization
import Testing

@testable import NCMailSync

private struct SchedulingHarness {
    let base: ContactsHarness
    let sync: SchedulingSync
    private let time = Clock()

    /// A clock a test moves by hand.
    private final class Clock: Sendable {
        let value = Mutex<Int64>(1_000_000)
    }

    var transport: FakeTransport { base.transport }

    /// - Parameter sleep: how it waits before another try. By default until the test is over.
    init(
        version: String = "36.0.0", capabilities: String = #"{"dav":{"absence-supported":true}}"#,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(600)) }
    ) async throws {
        base = try await ContactsHarness()
        let mail = MailClient(
            server: try #require(URL(string: "https://cloud.example.com")),
            credentials: BasicCredentials(loginName: "user", appPassword: "secret"), transport: base.transport,
            retryPolicy: .none)
        let snapshot = ServerSnapshot(
            serverVersion: version, apps: [], capabilitiesJSON: capabilities, refusedFeatures: [], checkedAt: .now)
        let time = time
        sync = SchedulingSync(
            store: base.store, dav: base.client, client: mail, loginId: base.loginId, snapshot: { snapshot },
            now: { time.value.withLock { $0 } }, sleep: sleep)
        await transport.stub(
            .propfind && .path("/remote.php/dav"), with: try .fixture("dav-current-user-principal.xml", status: 207))
        await transport.stub(
            .propfind && .pathSuffix("/principals/users/user"),
            with: try .fixture("dav-principal-ws46.xml", status: 207))
    }

    func advance(_ seconds: Int64) { time.value.withLock { $0 += seconds } }

    func row(_ kind: SchedulingKind, _ key: String) async throws -> ServerResultRecord? {
        try await base.store.serverResult(kind: kind.rawValue, key: key, loginId: base.loginId)
    }

    func answer<Value>(_ kind: SchedulingKind, _ key: String, as: Value.Type) async throws -> SchedulingAnswer<Value>? {
        try await row(kind, key).map(SchedulingAnswer<Value>.init)
    }

    func waiting() async throws -> [String: [String]] {
        try await answer(.talkWaiting, SchedulingKey.all, as: [String: [String]].self)?.value ?? [:]
    }

    func bodies(_ method: String, _ path: String) async -> [String] {
        await transport.requests.filter { $0.httpMethod == method && $0.url?.path().hasSuffix(path) == true }
            .map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) }
    }
}

@Suite("Scheduling")
struct SchedulingSyncTests {
    private static let day = DateInterval(
        start: Date(timeIntervalSince1970: 1_799_884_800), duration: 86_400)
    private static let outbox = RequestMatcher.method("POST") && .pathSuffix("/calendars/user/outbox")

    private func key(_ address: String) -> String { SchedulingKey.busy(address, in: Self.day) }

    // MARK: Busy times

    @Test("one request gives a row each, and somebody the server does not know is not free")
    func busyTimes() async throws {
        let harness = try await SchedulingHarness()
        await harness.transport.stub(Self.outbox, with: try .fixture("dav-freebusy-ws46.xml"))
        await harness.sync.requestBusyTimes(of: ["Admin@example.net", "nobody@unknown.example"], in: Self.day)
        await harness.sync.settle()

        let known = try await harness.answer(.busyTimes, key("admin@example.net"), as: BusyTimes.self)
        #expect(
            known?.value?.periods == [
                .init(
                    start: Self.day.start.addingTimeInterval(9 * 3_600),
                    end: Self.day.start.addingTimeInterval(10 * 3_600), kind: .busy)
            ])
        guard case .empty = try await harness.answer(.busyTimes, key("nobody@unknown.example"), as: BusyTimes.self)
        else {
            Issue.record("unknown has to be unknown")
            return
        }
        let bodies = await harness.bodies("POST", "/outbox/")
        #expect(bodies.count == 1)
        #expect(bodies.first?.contains("DTSTART:20270114T000000Z") == true)
        #expect(bodies.first?.contains("ORGANIZER:mailto:admin@example.net") == true)
    }

    @Test("somebody who is known and has nothing is free, which is an answer")
    func free() async throws {
        let harness = try await SchedulingHarness()
        await harness.transport.stub(Self.outbox, with: try .fixture("dav-freebusy-person-ws54.xml"))
        await harness.sync.requestBusyTimes(of: ["user2@example.com"], in: Self.day)
        await harness.sync.settle()
        #expect(
            try await harness.answer(.busyTimes, key("user2@example.com"), as: BusyTimes.self)?.value
                == BusyTimes(periods: []))
    }

    @Test("a fresh answer is not asked again, and a new person is asked for alone")
    func freshness() async throws {
        let harness = try await SchedulingHarness()
        await harness.transport.stub(Self.outbox, with: try .fixture("dav-freebusy-ws46.xml"))
        let both = ["admin@example.net", "nobody@unknown.example"]
        await harness.sync.requestBusyTimes(of: both, in: Self.day)
        await harness.sync.settle()
        await harness.sync.requestBusyTimes(of: both, in: Self.day)
        await harness.sync.settle()
        #expect(await harness.bodies("POST", "/outbox/").count == 1)
        await harness.sync.requestBusyTimes(of: both + ["third@example.net"], in: Self.day)
        await harness.sync.settle()
        let second = try #require(await harness.bodies("POST", "/outbox/").last)
        #expect(second.contains("third@example.net") && !second.contains("ATTENDEE:mailto:admin"))
        // Known times go stale in a minute, unknown ones later.
        harness.advance(61)
        await harness.sync.requestBusyTimes(of: both, in: Self.day)
        await harness.sync.settle()
        let third = try #require(await harness.bodies("POST", "/outbox/").last)
        #expect(third.contains("ATTENDEE:mailto:admin") && !third.contains("nobody"))
    }

    @Test("a failure says so where there was nothing, and keeps an answer there was")
    func failure() async throws {
        let harness = try await SchedulingHarness()
        await harness.transport.stubSequence(
            Self.outbox, [.status(503), try .fixture("dav-freebusy-ws46.xml"), .status(503)])
        await harness.sync.requestBusyTimes(of: ["admin@example.net"], in: Self.day)
        await harness.sync.settle()
        guard case .failed = try await harness.answer(.busyTimes, key("admin@example.net"), as: BusyTimes.self) else {
            Issue.record("a failure is a row")
            return
        }
        harness.advance(31)
        await harness.sync.requestBusyTimes(of: ["admin@example.net"], in: Self.day)
        await harness.sync.settle()
        let answer = try #require(try await harness.row(.busyTimes, key("admin@example.net")))
        harness.advance(61)
        await harness.sync.requestBusyTimes(of: ["admin@example.net"], in: Self.day)
        await harness.sync.settle()
        #expect(await harness.bodies("POST", "/outbox/").count == 3)
        #expect(try await harness.row(.busyTimes, key("admin@example.net")) == answer)
    }

    @Test("offline nothing is sent and no row says anything")
    func offline() async throws {
        let harness = try await SchedulingHarness()
        await harness.sync.apply(conditions: MirrorConditions(isOffline: true))
        await harness.sync.requestBusyTimes(of: ["admin@example.net"], in: Self.day)
        await harness.sync.requestRooms()
        await harness.sync.settle()
        #expect(await harness.transport.sendCount == 0)
        #expect(try await harness.row(.busyTimes, key("admin@example.net")) == nil)
        #expect(
            await !harness.sync.createConversation(named: "x", isPublic: true, about: "", key: "k").isSuccess)
    }

    // MARK: People

    @Test("the search finds users, with or without an address")
    func principals() async throws {
        let harness = try await SchedulingHarness()
        await harness.transport.stubSequence(
            .report,
            [
                try .fixture("dav-principal-search-ws46.xml", status: 207),
                try .fixture("dav-principal-by-email-ws54.xml", status: 207),
            ])
        await harness.sync.requestPrincipals(matching: " Alice ")
        await harness.sync.settle()
        #expect(
            try await harness.answer(.principalSearch, "alice", as: [FoundPrincipal].self)?.value
                == [FoundPrincipal(userId: "alice", name: "alice", email: nil)])
        await harness.sync.requestPrincipals(matching: "user2")
        await harness.sync.settle()
        #expect(
            try await harness.answer(.principalSearch, "user2", as: [FoundPrincipal].self)?.value
                == [FoundPrincipal(userId: "user2", name: "user2", email: "user2@example.com")])
    }

    @Test("an address becomes a user with a time zone, and nobody away is no failure")
    func details() async throws {
        let harness = try await SchedulingHarness()
        await harness.transport.stub(.report, with: try .fixture("dav-principal-by-email-ws54.xml", status: 207))
        await harness.transport.stub(.pathContains("/cloud/users/user2"), with: try .fixture("server-user-ws54.json"))
        await harness.transport.stub(.pathContains("/outOfOffice/user2"), with: .status(404))
        await harness.sync.requestDetails(of: ["User2@example.com"])
        await harness.sync.settle()
        #expect(
            try await harness.answer(.personDetails, "user2@example.com", as: PersonDetails.self)?.value
                == PersonDetails(userId: "user2", name: "user2", timeZone: "Africa/Tunis", absence: nil))
    }

    @Test("an absence is asked for only where the server has them")
    func absence() async throws {
        for (version, isAsked) in [("36.0.0", true), ("27.1.0", false)] {
            let harness = try await SchedulingHarness(version: version)
            await harness.transport.stub(.report, with: try .fixture("dav-principal-by-email-ws54.xml", status: 207))
            await harness.transport.stub(.pathContains("/cloud/users/"), with: .status(404))
            await harness.transport.stub(
                .pathSuffix("/outOfOffice/user2"), with: try .fixture("absence-ws60.json"))
            await harness.sync.requestDetails(of: ["user2@example.com"])
            await harness.sync.settle()
            let details = try await harness.answer(.personDetails, "user2@example.com", as: PersonDetails.self)?.value
            #expect(details?.timeZone == nil)
            #expect(details?.absence?.lastDay == (isAsked ? "2027-01-10" : nil))
            #expect(details?.absence?.replacementUserDisplayName == (isAsked ? "alice" : nil))
            #expect(
                await harness.transport.requests.contains { $0.url?.path().contains("outOfOffice") == true } == isAsked)
        }
    }

    @Test("working hours become a row, none are an empty one, and both are asked for once")
    func workingHours() async throws {
        let inbox = RequestMatcher.propfind && .pathSuffix("/calendars/user/inbox")
        for (fixture, days) in [("dav-working-hours-ws60.xml", 5), ("dav-working-hours-none-ws60.xml", nil)] {
            let harness = try await SchedulingHarness()
            await harness.transport.stub(inbox, with: try .fixture(fixture, status: 207))
            for _ in 0..<2 {
                await harness.sync.requestWorkingHours()
                await harness.sync.settle()
            }
            let answer = try #require(
                try await harness.answer(.workingHours, SchedulingKey.all, as: AppointmentAvailability.self))
            #expect(answer.value?.slots.values.count { !$0.isEmpty } == days)
            if days == nil, case .failed = answer { Issue.record("no working hours are no failure") }
            #expect(await harness.bodies("PROPFIND", "/inbox/").count == 1)
        }
    }

    @Test("a team is its members with an address")
    func team() async throws {
        let harness = try await SchedulingHarness()
        await harness.transport.stub(
            .pathContains("/circles/getmembers"), with: try .fixture("team-attendees-ws54.json"))
        await harness.sync.askGuests(ofTeam: "team/1")
        let guests = try #require(try await harness.answer(.teamGuests, "team/1", as: [TeamGuest].self)?.value)
        #expect(guests.map(\.email) == ["admin@example.net"])
        #expect(guests.first?.team?.hasPrefix("mailto:circle+") == true)
        let url = try #require(await harness.transport.requests.last?.url)
        #expect(
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                == [URLQueryItem(name: "circleId", value: "team/1")])
    }

    @Test("the owner of a calendar is found however the path is written")
    func principal() async throws {
        for path in ["principals/users/user", "https://cloud.example.com/remote.php/dav/principals/users/user/"] {
            let harness = try await SchedulingHarness()
            await harness.sync.requestPrincipal(path: path)
            await harness.sync.settle()
            #expect(
                try await harness.answer(.principal, path, as: FoundPrincipal.self)?.value
                    == FoundPrincipal(userId: "user", name: "admin", email: "admin@example.net"))
        }
    }

    // MARK: Rooms

    @Test("a server without a booking backend has none, which is what hides them")
    func noRooms() async throws {
        let harness = try await SchedulingHarness()
        await harness.transport.stub(
            .propfind && .pathContains("/principals/calendar-"),
            with: try .fixture("dav-principal-rooms-ws46.xml", status: 207))
        await harness.sync.requestRooms()
        await harness.sync.settle()
        let answer = try await harness.answer(.rooms, SchedulingKey.all, as: [BookableRoom].self)
        #expect(answer != nil && answer?.value == nil)
    }

    @Test("a room without an address cannot be booked")
    func roomMapping() throws {
        var principal = CalendarPrincipal(
            url: try #require(URL(string: "https://x.invalid/principals/calendar-rooms/a/")), sharee: "")
        principal.kind = .room
        principal.displayName = "Library"
        #expect(BookableRoom(principal) == nil)
        principal.email = "library@x.invalid"
        principal.room = RoomDetails(
            type: "meeting-room", seatingCapacity: 6, buildingName: "Inn", buildingAddress: "1 Main St",
            buildingStory: "2", roomNumber: "2.1", features: ["PROJECTOR"])
        #expect(
            BookableRoom(principal)
                == BookableRoom(
                    name: "Library", email: "library@x.invalid", type: "meeting-room", seats: 6, building: "Inn",
                    address: "1 Main St", floor: "2", number: "2.1", features: ["PROJECTOR"]))
        principal.kind = .resource
        #expect(BookableRoom(principal)?.isRoom == false)
    }

    // MARK: Talk

    // The development server has no Talk. Everything below is the shape `docs/conversation.md` and
    // `docs/participant.md` of nextcloud/spreed describe, and is not checked against a server.

    private static func ocs(_ data: String) -> StubResponse {
        .json(#"{"ocs":{"meta":{"status":"ok","statuscode":200,"message":"OK"},"data":\#(data)}}"#)
    }

    private static func room(
        _ token: String, type: Int = 3, participant: Int = 1, object: String = "", activity: Int = 0
    ) -> String {
        #"{"token":"\#(token)","displayName":"\#(token)","type":\#(type),"participantType":\#(participant),"objectType":"\#(object)","lastActivity":\#(activity)}"#
    }

    @Test("conversations the user moderates, without those of other events, the latest first")
    func conversations() async throws {
        let harness = try await SchedulingHarness()
        let rooms = [
            Self.room("old", activity: 1), Self.room("event", object: "event"), Self.room("guest", participant: 3),
            Self.room("one", type: 1), Self.room("group", type: 2, participant: 2, activity: 9),
            Self.room("password", object: "share:password"),
        ]
        await harness.transport.stub(
            .pathSuffix("/api/v4/room"), with: Self.ocs("[\(rooms.joined(separator: ","))]"))
        await harness.sync.requestConversations()
        await harness.sync.settle()
        #expect(
            try await harness.answer(.talkConversations, SchedulingKey.all, as: [TalkConversation].self)?.value
                == [
                    TalkConversation(token: "group", name: "group", isPublic: false),
                    TalkConversation(token: "old", name: "old", isPublic: true),
                ])
    }

    @Test("a new conversation is a row, and whoever it was made for moderates it")
    func newConversation() async throws {
        let harness = try await SchedulingHarness()
        await harness.transport.stub(.pathSuffix("/api/v4/room"), with: Self.ocs(Self.room("abc")))
        await harness.transport.stub(.method("POST") && .pathSuffix("/abc/participants"), with: Self.ocs("{}"))
        await harness.transport.stub(
            .method("GET") && .pathSuffix("/abc/participants"),
            with: Self.ocs(#"[{"attendeeId":7,"actorId":"michel","actorType":"users"}]"#))
        await harness.transport.stub(.pathSuffix("/abc/moderators"), with: Self.ocs("{}"))
        let outcome = await harness.sync.createConversation(
            named: "Tasting", isPublic: true, about: "", delegator: "michel", key: "k")
        #expect(outcome.isSuccess)
        #expect(
            try await harness.answer(.talkCreated, "k", as: TalkConversation.self)?.value?.token == "abc")
        #expect(await harness.bodies("POST", "/moderators") == [#"{"attendeeId":7}"#])
    }

    @Test(
        "signing out ends the making of a conversation", .timeLimit(.minutes(1)),
        arguments: ["POST /room", "POST /participants", "GET /participants"])
    func newConversationAndSignOut(stage: String) async throws {
        let harness = try await SchedulingHarness()
        await harness.transport.stub(.pathSuffix("/api/v4/room"), with: Self.ocs(Self.room("abc")))
        await harness.transport.stub(.method("POST") && .pathSuffix("/abc/participants"), with: Self.ocs("{}"))
        await harness.transport.stub(
            .method("GET") && .pathSuffix("/abc/participants"),
            with: Self.ocs(#"[{"attendeeId":7,"actorId":"michel","actorType":"users"}]"#))
        await harness.transport.stub(.pathSuffix("/abc/moderators"), with: Self.ocs("{}"))
        let parts = stage.split(separator: " ").map(String.init)
        async let stalled = harness.transport.stall(.method(parts[0]) && .pathSuffix(parts[1]))
        let sync = harness.sync
        let ended = Recorder()
        let command = Task {
            let outcome = await sync.createConversation(
                named: "Tasting", isPublic: true, about: "", delegator: "michel", key: "k")
            ended.record(outcome.isSuccess ? 1 : 0)
        }
        _ = await stalled
        let sent = await harness.transport.sendCount
        await sync.stop()
        await command.value
        #expect(ended.all == [0])
        #expect(await harness.transport.sendCount == sent)
        #expect(try await harness.row(.talkCreated, "k") == nil)
    }

    @Test("attendees are added as users or by address, the user is not, and offline they wait")
    func participants() async throws {
        let harness = try await SchedulingHarness()
        await harness.transport.stub(
            .report && .bodyContains("user2@example.com"),
            with: try .fixture("dav-principal-by-email-ws54.xml", status: 207))
        await harness.transport.stub(.report, with: try .fixture("dav-room-search-ws46.xml", status: 207))
        await harness.transport.stubSequence(
            .pathSuffix("/room/abc"), [Self.ocs(Self.room("abc")), Self.ocs(Self.room("abc", type: 2))])
        await harness.transport.stub(.pathSuffix("/abc/participants"), with: Self.ocs("{}"))
        let everybody = ["user2@example.com", "luke@elsewhere.example"]

        await harness.sync.apply(conditions: MirrorConditions(isOffline: true))
        await harness.sync.addParticipants(everybody, to: "abc")
        #expect(await harness.transport.sendCount == 0)
        #expect(
            try await harness.answer(.talkWaiting, SchedulingKey.all, as: [String: [String]].self)?.value
                == ["abc": everybody.sorted()])

        // Another launch.
        await harness.sync.apply(conditions: MirrorConditions())
        await harness.sync.settle()
        let sent = try await harness.bodies("POST", "/participants").map {
            try JSONDecoder().decode([String: String].self, from: Data($0.utf8))
        }
        #expect(
            Set(sent) == [
                ["newParticipant": "user2", "source": "users"],
                ["newParticipant": "luke@elsewhere.example", "source": "emails"],
            ])
        #expect(try await harness.answer(.talkWaiting, SchedulingKey.all, as: [String: [String]].self)?.value == nil)

        // A private conversation is for people with an account.
        await harness.sync.addParticipants(["luke@elsewhere.example"], to: "abc")
        await harness.sync.settle()
        #expect(await harness.bodies("POST", "/participants").count == 2)
    }

    @Test("events saved at the same time all keep their people")
    func savedTogether() async throws {
        let harness = try await SchedulingHarness()
        await harness.sync.apply(conditions: MirrorConditions(isOffline: true))
        await withTaskGroup { group in
            for index in 0..<20 {
                group.addTask {
                    await harness.sync.addParticipants(["p\(index)@example.com"], to: "room\(index % 4)")
                }
            }
        }
        let waiting = try await harness.waiting()
        #expect(waiting.count == 4)
        #expect(waiting.values.flatMap(\.self).count == 20)
    }

    @Test(
        "whoever could not be added for now waits, and is the only one to be tried again",
        arguments: [StubResponse.status(429), .status(503), .status(500), .status(401)])
    func temporaryFailure(answer: StubResponse) async throws {
        let harness = try await SchedulingHarness()
        await harness.transport.stub(.report, with: try .fixture("dav-room-search-ws46.xml", status: 207))
        await harness.transport.stub(.pathSuffix("/room/abc"), with: Self.ocs(Self.room("abc")))
        await harness.transport.stubSequence(
            .pathSuffix("/abc/participants"), [Self.ocs("{}"), answer, Self.ocs("{}")])
        await harness.sync.addParticipants(["a@example.com", "b@example.com"], to: "abc")
        await harness.sync.settle()
        #expect(try await harness.waiting() == ["abc": ["b@example.com"]])

        await harness.sync.apply(conditions: MirrorConditions(isOffline: true))
        await harness.sync.apply(conditions: MirrorConditions())
        await harness.sync.settle()
        #expect(try await harness.waiting().isEmpty)
        let sent = await harness.bodies("POST", "/participants")
        #expect(sent.map { $0.contains("a@example.com") } == [true, false, false])
    }

    @Test("it tries again by itself, later each time, or when the server says", .timeLimit(.minutes(1)))
    func backoff() async throws {
        let waits = Recorder()
        let harness = try await SchedulingHarness(sleep: { waits.record($0.components.seconds) })
        await harness.transport.stub(.report, with: try .fixture("dav-room-search-ws46.xml", status: 207))
        await harness.transport.stub(.pathSuffix("/room/abc"), with: Self.ocs(Self.room("abc")))
        await harness.transport.stubSequence(
            .pathSuffix("/abc/participants"),
            [.status(500), .status(500), StubResponse(status: 429, headers: ["Retry-After": "40"]), Self.ocs("{}")])
        await harness.sync.addParticipants(["a@example.com"], to: "abc")
        while try await !harness.waiting().isEmpty { await Task.yield() }
        await harness.sync.settle()
        #expect(waits.all == [2, 8, 40])
        #expect(await harness.bodies("POST", "/participants").count == 4)
    }

    @Test("a conversation that cannot be read for now keeps its people, and one that is gone does not")
    func temporaryRoomFailure() async throws {
        let harness = try await SchedulingHarness()
        await harness.transport.stub(.pathSuffix("/room/busy"), with: .status(500))
        await harness.transport.stub(.pathSuffix("/room/gone"), with: .status(404))
        await harness.sync.apply(conditions: MirrorConditions(isOffline: true))
        for token in ["busy", "gone"] { await harness.sync.addParticipants(["a@example.com"], to: token) }
        await harness.sync.apply(conditions: MirrorConditions())
        await harness.sync.settle()
        #expect(try await harness.waiting() == ["busy": ["a@example.com"]])
    }
}
