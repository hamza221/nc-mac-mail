// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Testing

@testable import NCMailSync

/// The two delegation groups of a server that takes its time. Its answers are the recorded ones with
/// other members.
private actor DelegateServer: MailTransport {
    private(set) var members: [String: [String]]

    init(writers: [String]) { members = ["calendar-proxy-write": writers, "calendar-proxy-read": []] }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        let answer = try answer(request, url)
        // Whoever asks meanwhile gets the same answer.
        for _ in 0..<50 { await Task.yield() }
        return (
            answer.body,
            try #require(
                HTTPURLResponse(
                    url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers))
        )
    }

    private func answer(_ request: URLRequest, _ url: URL) throws -> StubResponse {
        let group = url.lastPathComponent
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        if request.httpMethod == "PROPPATCH" {
            members[group] = body.matches(of: /principals\/users\/([a-z]+)\//).map {
                "/remote.php/dav/principals/users/\($0.1)/"
            }
            return try .fixture("dav-delegates-set-ws46.xml", status: 207)
        }
        if let people = members[group] {
            let alice = "<d:href>/remote.php/dav/principals/users/alice/</d:href>"
            let text = String(decoding: try FixtureBytes.data("dav-delegates-ws46.xml"), as: UTF8.self)
                .replacingOccurrences(of: alice, with: people.map { "<d:href>\($0)</d:href>" }.joined())
            return StubResponse(status: 207, body: Data(text.utf8))
        }
        return switch group {
        case "dav": try .fixture("dav-current-user-principal.xml", status: 207)
        case "user": try .fixture("dav-principal-ws46.xml", status: 207)
        default: .status(404)
        }
    }
}

/// Every online command of calendar management against recorded answers: when it works, when the
/// server refuses, and offline.
@Suite("Calendar management commands")
struct CalendarManagerTests {
    private static let home = "https://cloud.example.com/remote.php/dav/calendars/user/"
    private static let alice = "principal:principals/users/alice"
    private static let own: RequestMatcher =
        .propfind && .pathSuffix("/principals/users/user") && .bodyContains("calendar-user-address-set")
    private static let state: RequestMatcher = .propfind && .depth("0") && .pathContains("/calendars/user/")

    private static func sharees(_ type: String) -> RequestMatcher {
        .pathSuffix("/sharees")
            && RequestMatcher("itemType=\(type)") { $0.url?.query()?.contains("itemType=\(type)") == true }
    }

    private let store: MailStore
    private let transport = FakeTransport()
    private let loginId: Int64
    private let calendar: Int64
    private let refreshes = Recorder()
    private let manager: CalendarManager

    init() async throws {
        store = try MailStore.inMemory()
        let server = try #require(URL(string: "https://cloud.example.com"))
        let identity = ServerIdentity(serverURL: server, loginName: "user")
        let id = try #require(try await store.ensureLogin(identity).id)
        loginId = id
        calendar = try #require(
            try await store.upsert(
                calendar: CalendarRecord(
                    loginId: id, url: Self.home + "ncmail-ws46-a-135362/", displayName: "Mine", fetchedAt: 0,
                    canShare: true, canPublish: true)
            ).id)
        let credentials = BasicCredentials(loginName: "user", appPassword: "secret")
        manager = CalendarManager(
            store: store, dav: DAVClient(server: server, credentials: credentials, transport: transport),
            client: MailClient(server: server, credentials: credentials, transport: transport), loginId: id,
            refresh: { [refreshes] in refreshes.record(0) }, now: { Date(timeIntervalSince1970: 1_800_000_000) })
        await transport.stub(
            .propfind && .path("/remote.php/dav"), with: try .fixture("dav-current-user-principal.xml", status: 207))
        await transport.stub(Self.own, with: try .fixture("dav-principal-ws46.xml", status: 207))
    }

    private func record() async throws -> CalendarRecord { try #require(try await store.calendar(id: calendar)) }

    private func answer<Value: Decodable>(
        _ type: Value.Type, _ kind: String, key: String = "all"
    ) async throws -> Value? {
        try await store.serverResult(kind: kind, key: key, loginId: loginId)?.answer(as: type)
    }

    private func bodies(_ matcher: RequestMatcher) async -> [String] {
        await transport.requests.filter(matcher.matches).map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) }
    }

    private func offline() async {
        await transport.fail(.any, times: .max, then: .status(500))
    }

    private func expectOffline(_ command: CalendarManagementCommand) async {
        guard case .failure(.transport) = await manager.run(command) else {
            Issue.record("\(command) did not say that there is no connection")
            return
        }
    }

    // MARK: - Sharing

    @Test func aShareIsWhatTheServerHasAfterwards() async throws {
        await transport.stub(.method("POST"), with: .status(200))
        await transport.stubSequence(
            Self.state,
            [
                try .fixture("dav-calendar-state-read-ws55.xml", status: 207),
                try .fixture("dav-calendar-state-edit-ws55.xml", status: 207),
                try .fixture("dav-calendar-state-private-ws55.xml", status: 207),
            ])

        #expect(await manager.run(.share(calendarId: calendar, with: Self.alice, canWrite: false)).isSuccess)
        #expect(
            try await record().shares == [CalendarShare(principal: Self.alice, displayName: "alice", canWrite: false)])
        #expect(await manager.run(.share(calendarId: calendar, with: Self.alice, canWrite: true)).isSuccess)
        #expect(try await record().shares.map(\.canWrite) == [true])
        #expect(await manager.run(.unshare(calendarId: calendar, from: Self.alice)).isSuccess)
        #expect(try await record().shares.isEmpty)

        let sent = await bodies(.method("POST"))
        #expect(sent.count == 3)
        #expect(sent[0].contains("<o:read/>") && sent[1].contains("<o:read-write/>") && sent[2].contains("<o:remove>"))
        #expect(refreshes.all.count == 3)
        // Nothing else of the row was touched.
        #expect(try await record().displayName == "Mine")
    }

    /// The server says 200 to a share with somebody it does not allow, and shares nothing (recorded).
    @Test func aShareTheServerSkippedIsAFailure() async throws {
        await transport.stub(.method("POST"), with: try .recordedHeaders("dav-calendar-share-ignored-ws55.txt"))
        await transport.stub(Self.state, with: try .fixture("dav-calendar-state-private-ws55.xml", status: 207))
        let outcome = await manager.run(
            .share(calendarId: calendar, with: "principal:principals/users/nobody-ws55", canWrite: false))
        guard case .failure(.forbidden) = outcome else {
            Issue.record("a skipped share counted as done")
            return
        }
        #expect(try await record().shares.isEmpty)
    }

    /// What was asked for is not what is shown: only what the server lists is.
    @Test func aLowerRightThanAskedForIsAFailureAndShown() async throws {
        await transport.stub(.method("POST"), with: .status(200))
        await transport.stub(Self.state, with: try .fixture("dav-calendar-state-read-ws55.xml", status: 207))
        #expect(await !manager.run(.share(calendarId: calendar, with: Self.alice, canWrite: true)).isSuccess)
        #expect(try await record().shares.map(\.canWrite) == [false])
    }

    @Test func refusedAndOfflineChangeNothing() async throws {
        await transport.stub(.method("POST"), with: .status(403))
        guard case .failure(.forbidden) = await manager.run(.unshare(calendarId: calendar, from: Self.alice)) else {
            Issue.record("403 is not forbidden")
            return
        }
        let before = try await record()
        #expect(before.shares.isEmpty)
    }

    @Test func offlineEveryCommandSaysSo() async throws {
        await offline()
        // The stubs of `init` come first and answer; these fail at their own first request.
        for command: CalendarManagementCommand in [
            .share(calendarId: calendar, with: Self.alice, canWrite: true),
            .unshare(calendarId: calendar, from: Self.alice),
            .publish(calendarId: calendar), .unpublish(calendarId: calendar), .findSharees("ali"), .readTrash,
            .readDelegates, .delegate(to: URL(filePath: "/x"), .read), .revokeDelegate(URL(filePath: "/x")),
        ] { await expectOffline(command) }
        #expect(try await record().shares.isEmpty)
        #expect(try await answer(CalendarTrash.self, CalendarManagementRow.trash) == nil)
        #expect(try await answer([CalendarDelegate].self, CalendarManagementRow.delegates) == nil)
        #expect(refreshes.all.isEmpty)
    }

    // MARK: - Publishing

    @Test func aCalendarIsPublishedOnceAndTheLinkIsKept() async throws {
        await transport.stubSequence(
            Self.state,
            [
                try .fixture("dav-calendar-state-private-ws55.xml", status: 207),
                try .fixture("dav-calendar-publish-url-ws46.xml", status: 207),
                try .fixture("dav-calendar-state-published-ws55.xml", status: 207),
            ])
        await transport.stub(.method("POST") && .bodyContains("publish-calendar"), with: .status(202))
        #expect(await manager.run(.publish(calendarId: calendar)).isSuccess)
        let link = try #require(try await record().publishURL)
        #expect(link.contains("/public-calendars/"))

        // Published already: no second link.
        #expect(await manager.run(.publish(calendarId: calendar)).isSuccess)
        #expect(await bodies(.method("POST")).count == 1)
        #expect(try await record().publishURL == link)
    }

    @Test func unpublishingTakesTheLinkAway() async throws {
        try await store.setCalendarSharing(sharesJSON: "[]", publishURL: Self.home + "p", calendarId: calendar)
        await transport.stub(.method("POST"), with: .status(200))
        await transport.stub(Self.state, with: try .fixture("dav-calendar-state-private-ws55.xml", status: 207))
        #expect(await manager.run(.unpublish(calendarId: calendar)).isSuccess)
        #expect(try await record().publishURL == nil)
        #expect(await bodies(.method("POST")).first?.contains("unpublish-calendar") == true)
    }

    @Test func theLinkIsEmailedByItsToken() async throws {
        #expect(await !manager.run(.emailPublicLink(calendarId: calendar, to: "a@example.com")).isSuccess)
        #expect(await transport.sendCount == 0)
        try await store.setCalendarSharing(
            sharesJSON: "[]", publishURL: "https://cloud.example.com/remote.php/dav/public-calendars/toKen/",
            calendarId: calendar)
        await transport.stubSequence(
            .pathSuffix("/public/sendmail"), [try .fixture("calendar-link-sent-ws46.json"), .status(429)])
        #expect(await manager.run(.emailPublicLink(calendarId: calendar, to: "a@example.com")).isSuccess)
        let body = try #require(await bodies(.pathSuffix("/public/sendmail")).first)
        #expect(body.contains(#""token":"toKen""#) && body.contains(#""recipient":"a@example.com""#))
        guard
            case .failure(.rateLimited(let wait)) = await manager.run(
                .emailPublicLink(calendarId: calendar, to: "a@example.com"))
        else {
            Issue.record("429 has to say how long")
            return
        }
        #expect(wait == .seconds(100))
    }

    // MARK: - Finding people

    private func allow(_ version: Int, circles: Bool = true) async throws {
        try await store.save(
            serverSnapshot: ServerSnapshotRecord(
                loginId: loginId, serverVersion: "\(version).0.0", apps: ["calendar"],
                capabilitiesJSON: circles ? #"{"circles":{}}"# : "{}", checkedAt: 1))
    }

    private func stubPeople() async throws {
        await transport.stub(.report, with: try .fixture("dav-principal-search-ws46.xml", status: 207))
        await transport.stub(
            Self.sharees("principals"), with: try .fixture("calendar-sharee-teams-ws55.json"))
        await transport.stub(Self.sharees("calendar"), with: try .fixture("calendar-sharee-remotes-ws55.json"))
    }

    @Test func peopleTeamsAndOtherServersAreOneList() async throws {
        try await allow(36)
        try await stubPeople()
        #expect(await manager.run(.findSharees("desk")).isSuccess)
        let found = try #require(try await answer([CalendarSharee].self, CalendarManagementRow.sharees, key: "desk"))
        #expect(found.map(\.kind) == [.user, .team, .remoteUser])
        #expect(found[0].principal == Self.alice && found[0].url?.path().hasSuffix("/principals/users/alice/") == true)
        #expect(found[1].name == "ncmail-ws55 desk" && found[1].url == nil)
        #expect(found[2].principal == "principal:principals/remote-users/dXNlckBleGFtcGxlLmNvbQ==")
        #expect(found[2].name == "sookie (dragonfly.example.org)")
    }

    @Test func whatTheServerLacksIsNotAskedFor() async throws {
        try await allow(31, circles: false)
        try await stubPeople()
        #expect(await manager.run(.findSharees("desk")).isSuccess)
        let found = try #require(try await answer([CalendarSharee].self, CalendarManagementRow.sharees, key: "desk"))
        #expect(found.map(\.kind) == [.user])
        #expect(await bodies(.pathSuffix("/sharees")).isEmpty)
    }

    /// Teams that do not answer cost nobody else anything, and old searches do not pile up.
    @Test func aFailedExtraAndAnOldSearch() async throws {
        try await allow(36)
        try await store.upsert(
            serverResult: ServerResultRecord(
                loginId: loginId, kind: CalendarManagementRow.sharees, key: "old", payloadJSON: "{}", fetchedAt: 1))
        await transport.stub(.report, with: try .fixture("dav-principal-search-ws46.xml", status: 207))
        await transport.stub(.pathSuffix("/sharees"), with: .status(404))
        #expect(await manager.run(.findSharees("ali")).isSuccess)
        #expect(try await answer([CalendarSharee].self, CalendarManagementRow.sharees, key: "ali")?.count == 1)
        #expect(try await store.serverResult(kind: CalendarManagementRow.sharees, key: "old", loginId: loginId) == nil)
    }

    // MARK: - Trash bin

    private func stubTrash(_ objects: String = "dav-trash-objects-ws46.xml") async throws {
        await transport.stub(
            .propfind && .depth("1") && .header("X-NC-CalDAV-Webcal-Caching", "On"),
            with: try .fixture("dav-calendar-home-ws46.xml", status: 207))
        await transport.stub(
            .propfind && .depth("1"), with: try .fixture("dav-calendar-home-subscriptions-ws46.xml", status: 207))
        await transport.stubSequence(
            .report,
            [try .fixture(objects, status: 207), try .fixture("dav-sync-empty.xml", status: 207)])
    }

    @Test func theTrashHoldsCalendarsAndEvents() async throws {
        try await stubTrash()
        #expect(await manager.run(.readTrash).isSuccess)
        let trash = try #require(try await answer(CalendarTrash.self, CalendarManagementRow.trash))
        #expect(trash.retentionDays == 30 && !trash.isOff)
        #expect(Set(trash.items.map(\.kind)) == [.calendar, .event])
        let event = try #require(trash.items.first { $0.kind == .event })
        #expect(event.title == "WS46 fixture event" && event.calendarId == calendar && !event.isAllDay)
        #expect(event.start == Date(timeIntervalSince1970: 1_799_917_200))
        let deleted = try #require(trash.items.first { $0.kind == .calendar })
        #expect(deleted.title == "WS46 B" && deleted.canChange && deleted.deletedAt != nil)
    }

    @Test func restoringMovesItAndListsAgain() async throws {
        try await stubTrash()
        _ = await manager.run(.readTrash)
        let event = try #require(
            try await answer(CalendarTrash.self, CalendarManagementRow.trash)?.items.first { $0.kind == .event })
        await transport.stubSequence(
            .method("MOVE"), [try .recordedHeaders("dav-trash-restore-ws46.txt"), .status(403)])
        #expect(await manager.run(.restore(event.url)).isSuccess)
        let sent = try #require(await transport.requests.first { $0.httpMethod == "MOVE" })
        #expect(sent.url == event.url)
        #expect(sent.value(forHTTPHeaderField: "Destination")?.hasSuffix("/trashbin/restore/file") == true)
        #expect(try await answer(CalendarTrash.self, CalendarManagementRow.trash)?.items.map(\.kind) == [.calendar])
        #expect(refreshes.all.count == 1)

        guard case .failure(.forbidden) = await manager.run(.restore(event.url)) else {
            Issue.record("a refused restore has to say so")
            return
        }
        #expect(refreshes.all.count == 1)
    }

    /// An event is deleted at its address in the trash; a calendar only with the header that skips it.
    @Test func deletingForeverGoesOnAfterAFailure() async throws {
        try await stubTrash()
        _ = await manager.run(.readTrash)
        let items = try #require(try await answer(CalendarTrash.self, CalendarManagementRow.trash)).items
        await transport.stub(.method("DELETE") && .pathContains("/trashbin/"), with: .status(404))
        await transport.stub(.method("DELETE"), with: .status(403))
        let calendarFirst = items.sorted { $0.kind == .calendar && $1.kind != .calendar }
        guard case .failure(.forbidden) = await manager.run(.deleteForever(calendarFirst.map(\.url))) else {
            Issue.record("one that was refused has to be told")
            return
        }
        let sent = await transport.requests.filter { $0.httpMethod == "DELETE" }
        #expect(sent.map(\.url) == calendarFirst.map(\.url))
        #expect(sent.map { $0.value(forHTTPHeaderField: "X-NC-CalDAV-No-Trashbin") } == ["1", nil])
    }

    @Test func aServerWithoutATrashBin() {
        let home = CalendarHome(url: URL(filePath: "/home/"))
        #expect(CalendarTrash(home: home, objects: [], calendars: [], zone: .gmt).isOff)
        var off = home
        off.trashBin = CalendarTrashBin(url: home.url, retention: .seconds(0))
        #expect(CalendarTrash(home: off, objects: [], calendars: [], zone: .gmt).isOff)
        off.trashBin = CalendarTrashBin(url: home.url, retention: .seconds(86_401))
        #expect(CalendarTrash(home: off, objects: [], calendars: [], zone: .gmt).retentionDays == 2)
    }

    /// Where something was: the login's own calendar, one shared to it, and one of a delegator's.
    @Test func whereADeletedEventWas() throws {
        func row(_ id: Int64, _ url: String, delegator: String? = nil) -> CalendarRecord {
            CalendarRecord(
                id: id, loginId: 1, url: "https://h/remote.php/dav/calendars/" + url, fetchedAt: 0,
                delegatorURL: delegator)
        }
        let rows = [
            row(1, "user/work/"), row(2, "user/work_shared_by_alice/"),
            row(3, "alice/work/", delegator: "https://h/remote.php/dav/principals/users/alice/"),
        ]
        func object(_ uri: String, source: String = "work", delegator: String? = nil) -> TrashedCalendarObject {
            TrashedCalendarObject(
                url: URL(filePath: "/t/\(uri).ics"), calendarData: "nothing", calendarURI: uri,
                sourceCalendarURI: source, ownerPrincipal: nil, delegator: delegator, deletedAt: nil)
        }
        let trash = CalendarTrash(
            home: CalendarHome(url: URL(filePath: "/home/")),
            objects: [
                object("work"), object("work_shared_by_alice"),
                object("work_delegated_by_alice", delegator: "principals/users/alice"), object("gone", source: "gone"),
            ], calendars: rows, zone: .gmt)
        let found = Dictionary(
            uniqueKeysWithValues: trash.items.map { ($0.url.deletingPathExtension().lastPathComponent, $0.calendarId) })
        #expect(found == ["work": 1, "work_shared_by_alice": 2, "work_delegated_by_alice": 3, "gone": nil])
    }

    // MARK: - Delegates

    private static let read: RequestMatcher = .pathSuffix("/calendar-proxy-read")
    private static let write: RequestMatcher = .pathSuffix("/calendar-proxy-write")
    private let user = URL(string: "https://cloud.example.com/remote.php/dav/principals/users/alice/")

    /// The recorded empty group is the write group's answer without its member.
    private func stubGroups() async throws {
        await transport.stub(.propfind && Self.write, with: try .fixture("dav-delegates-ws46.xml", status: 207))
        let text = String(decoding: try FixtureBytes.data("dav-delegates-ws46.xml"), as: UTF8.self)
            .replacingOccurrences(of: "<d:href>/remote.php/dav/principals/users/alice/</d:href>", with: "")
        await transport.stub(.propfind && Self.read, with: StubResponse(status: 207, body: Data(text.utf8)))
        await transport.stub(
            .propfind && .pathSuffix("/principals/users/alice"),
            with: try .fixture("dav-delegator-principal-ws49.xml", status: 207))
        await transport.stub(.proppatch, with: try .fixture("dav-delegates-set-ws46.xml", status: 207))
    }

    @Test func delegatesHaveNamesAndRights() async throws {
        try await stubGroups()
        #expect(await manager.run(.readDelegates).isSuccess)
        let delegates = try #require(try await answer([CalendarDelegate].self, CalendarManagementRow.delegates))
        #expect(delegates.map(\.access) == [.write] && delegates.map(\.url) == [user])
        #expect(delegates.first?.name.isEmpty == false)
    }

    /// Editor to viewer: into the readers first, then out of the writers.
    @Test func changingADelegateNeverLeavesNone() async throws {
        try await stubGroups()
        let user = try #require(user)
        #expect(await manager.run(.delegate(to: user, .read)).isSuccess)
        let sent = await transport.requests.filter { $0.httpMethod == "PROPPATCH" }
        #expect(sent.compactMap { $0.url?.lastPathComponent } == ["calendar-proxy-read", "calendar-proxy-write"])
        let bodies = await bodies(.proppatch)
        #expect(bodies[0].contains("principals/users/alice/") && !bodies[1].contains("principals/users/alice/"))
    }

    @Test func revokingOnlyTouchesTheirGroup() async throws {
        try await stubGroups()
        #expect(await manager.run(.revokeDelegate(try #require(user))).isSuccess)
        #expect(await transport.requests.filter { $0.httpMethod == "PROPPATCH" }.count == 1)
    }

    /// Each request replaces the whole group, so the second has to start from what the first left.
    @Test func accessTakenFromTwoAtOnceIsTakenFromBoth() async throws {
        let server = try #require(URL(string: "https://cloud.example.com"))
        let people = ["alice", "bob", "carol"].map { "/remote.php/dav/principals/users/\($0)/" }
        let groups = DelegateServer(writers: people)
        let credentials = BasicCredentials(loginName: "user", appPassword: "secret")
        let manager = CalendarManager(
            store: store, dav: DAVClient(server: server, credentials: credentials, transport: groups),
            client: MailClient(server: server, credentials: credentials, transport: groups), loginId: loginId,
            refresh: {})
        let users = people.compactMap { URL(string: $0, relativeTo: server)?.absoluteURL }
        async let first = manager.run(.revokeDelegate(users[0]))
        async let second = manager.run(.revokeDelegate(users[1]))
        async let third = manager.run(.delegate(to: users[2], .read))
        let outcomes = await [first, second, third]
        #expect(outcomes.map(\.isSuccess) == [true, true, true])
        #expect(await groups.members == ["calendar-proxy-write": [], "calendar-proxy-read": [people[2]]])
        let listed = try #require(try await answer([CalendarDelegate].self, CalendarManagementRow.delegates))
        #expect(listed.map(\.url) == [users[2]] && listed.map(\.access) == [.read])
    }

    // MARK: - Signing out

    /// One request of each command that has several, and one more command that waits for its turn.
    @Test(.timeLimit(.minutes(1)), arguments: ["PROPPATCH", "/calendar-proxy-write", "POST", "home", "/sharees"])
    func aCommandEndsWithTheSignOut(stage: String) async throws {
        try await allow(36)
        try await stubPeople()
        try await stubGroups()
        try await stubTrash()
        await transport.stub(.method("POST"), with: .status(200))
        let user = try #require(user)
        let (command, request): (CalendarManagementCommand, RequestMatcher) =
            switch stage {
            case "PROPPATCH": (.delegate(to: user, .read), .proppatch)
            case "POST": (.share(calendarId: calendar, with: Self.alice, canWrite: true), .method("POST"))
            case "home": (.readTrash, .propfind && .pathSuffix("/calendars/user"))
            case "/sharees": (.findSharees("desk"), .report)
            default: (.revokeDelegate(user), .propfind && Self.write)
            }
        async let stalled = transport.stall(request)
        async let outcome = manager.run(command)
        _ = await stalled
        async let waiting = manager.run(command)
        // Teams and people elsewhere are asked for beside the search.
        if stage == "/sharees" { while await bodies(.pathSuffix("/sharees")).count < 2 { await Task.yield() } }
        let sent = await transport.sendCount
        await manager.stop()
        // Only a request that was cancelled ever comes back.
        #expect(await !outcome.isSuccess)
        #expect(await !waiting.isSuccess)
        #expect(await !manager.run(.readDelegates).isSuccess)
        #expect(await transport.sendCount == sent)
        #expect(refreshes.all.isEmpty)
        #expect(try await answer([CalendarDelegate].self, CalendarManagementRow.delegates) == nil)
    }

    @Test func aRefusedDelegateIsNotListed() async throws {
        await transport.stub(.proppatch, with: .status(403))
        try await stubGroups()
        let other = try #require(URL(string: "https://cloud.example.com/remote.php/dav/principals/users/bob/"))
        #expect(await !manager.run(.delegate(to: other, .write)).isSuccess)
        #expect(try await answer([CalendarDelegate].self, CalendarManagementRow.delegates)?.first?.url == user)
    }
}
