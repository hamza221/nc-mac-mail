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

/// Joining, a team's settings and picture, what belongs to a team, groups and related items (WS-67), over
/// the `teams` recordings.
@Suite("Team rows")
struct TeamRowsTests {
    private typealias Fixture = ServerResultFetcherTests.Fixture

    private static func fixture(circles: String = "circles.json") async throws -> Fixture {
        let f = try await ServerResultFetcherTests.fixture()
        await f.transport.stub(TeamsFetcherTests.capabilities, with: try .fixture("capabilities.json"))
        await f.transport.stub(TeamsFetcherTests.members, with: try .fixture("team-members-ws67.json"))
        await f.transport.stub(TeamsFetcherTests.circles, with: try .fixture(circles))
        return f
    }

    private static func answer<Value: Decodable>(
        _ f: Fixture, _ kind: ServerResultKind, _ key: String, as type: Value.Type
    ) async throws -> Value? {
        await f.fetcher.request(kind: kind, key: key, force: true)
        await f.fetcher.settle()
        return try await f.seeded.store.serverResult(kind: kind.rawValue, key: key, loginId: f.loginId)?.answer(
            as: type)
    }

    private static func body(_ request: URLRequest) throws -> AnyJSON {
        try JSONDecoder().decode(AnyJSON.self, from: try #require(request.httpBody))
    }

    private static func writes(_ f: Fixture) async -> [URLRequest] {
        await f.transport.requests.filter { $0.httpMethod != "GET" }
    }

    // MARK: Reading teams

    /// Asking for them would be refused, and every refusal slows the next requests of this address down.
    @Test(
        "members are asked for only where the login is in the team",
        arguments: ["teams-visible-ws67.json", "teams-pending-ws67.json"])
    func outsidersDoNotAskForMembers(list: String) async throws {
        let f = try await Self.fixture(circles: list)
        await f.fetcher.request(kind: .teams, key: ServerResultKind.teamsKey)
        await f.fetcher.settle()

        let team = try #require(try await f.seeded.store.teams(loginId: f.loginId).first)
        #expect(team.displayName == "ncmail-ws67 crew")
        #expect(try await f.seeded.store.teamMembers(teamId: try #require(team.id)).isEmpty)
        #expect(await f.transport.requests.allSatisfy { $0.url?.path.hasSuffix("/members") == false })
    }

    @Test func passwordsAndInvitationCodesAreNotKept() async throws {
        let f = try await Self.fixture(circles: "teams-own-ws67.json")
        await f.fetcher.request(kind: .teams, key: ServerResultKind.teamsKey)
        await f.fetcher.settle()

        let raw = try #require(try await f.seeded.store.teams(loginId: f.loginId).first?.rawJSON)
        #expect(!raw.contains("\"password_single\"") && !raw.contains("invitationCode"))
        #expect(raw.contains("\"hasPassword\":true") && raw.contains("\"enforce_password\":\"true\""))
    }

    @Test func aUserOfAnotherServerIsNotTheOneWithTheSameNameHere() throws {
        let recorded = try JSONDecoder().decode(
            OCSResponse<AnyJSON>.self, from: try FixtureBytes.data("team-members-ws67.json"))
        guard case .array(let members) = recorded.data, let here = members.first, case .object(var there) = here else {
            Issue.record("expected members")
            return
        }
        there["local"] = .bool(false)
        there["instance"] = .string("cloud.example.org")
        let rows = try teamMemberRecords([here, .object(there)], teamId: 1)
        #expect(rows.map(\.userId) == ["1:admin", "1:admin@cloud.example.org"])
    }

    // MARK: Commands

    @Test func joiningRefreshesTheTeamsAndSaysWhyItWasRefused() async throws {
        let f = try await Self.fixture(circles: "teams-pending-ws67.json")
        await f.transport.stubSequence(
            .method("PUT") && .pathSuffix("/t1/join"),
            [try .fixture("team-join-ws67.json"), try .fixture("team-join-again-ws67.json", status: 400)])

        #expect(await f.fetcher.run(.join(teamId: "t1")).isSuccess)
        let raw = try #require(try await f.seeded.store.teams(loginId: f.loginId).first?.rawJSON)
        #expect(raw.contains("\"status\":\"Requesting\""))

        #expect(await f.fetcher.run(.join(teamId: "t1")).serverMessage == "Already requesting to join the team")
    }

    @Test(
        "a name or an option the server refuses comes back with its words",
        arguments: [
            ("team-name-short-ws67.json", false, "Circle name is too short"),
            ("team-local-refused-ws67.json", true, "circle configuration not supported"),
        ])
    func refusedCreation(answer: String, isLocal: Bool, message: String) async throws {
        let f = try await Self.fixture()
        await f.transport.stub(.method("POST"), with: try .fixture(answer, status: 400))
        #expect(await f.fetcher.run(.create(name: "ab", isLocal: isLocal)).serverMessage == message)
        let request = try #require(await f.transport.requests.first)
        #expect(try Self.body(request).objectValue?["local"] == .bool(isLocal))
    }

    @Test func aSettingIsSentByItsName() async throws {
        let f = try await Self.fixture()
        await f.transport.stub(
            .method("PUT") && .pathSuffix("/t1/setting"), with: try .fixture("team-setting-ws67.json"))
        #expect(await f.fetcher.run(.setSetting(teamId: "t1", .onePassword, value: "true")).isSuccess)
        #expect(
            try Self.body(try #require(await Self.writes(f).first))
                == .object(["setting": .string("password_single_enabled"), "value": .string("true")]))
    }

    // MARK: The picture

    @Test func aNewPictureIsReadBack() async throws {
        let f = try await Self.fixture()
        let avatar = RequestMatcher.pathSuffix("/t1/avatar")
        await f.transport.stub(
            .method("POST") && avatar && .multipartField(named: "file"),
            with: try .fixture("team-picture-set-ws67.json"))
        await f.transport.stub(.method("DELETE") && avatar, with: try .fixture("team-picture-removed-ws67.json"))
        await f.transport.stubSequence(
            .method("GET") && avatar,
            [try .fixture("team-picture-ws67.png"), try .fixture("team-picture-none-ws67.json", status: 404)])

        #expect(await f.fetcher.run(.setPicture(teamId: "t1", jpeg: Data([1, 2]))).isSuccess)
        let row = try await f.seeded.store.serverResult(kind: "teamPicture", key: "t1", loginId: f.loginId)
        #expect(row?.answer(as: TeamPicture.self)?.data == (try FixtureBytes.data("team-picture-ws67.png")))

        #expect(await f.fetcher.run(.removePicture(teamId: "t1")).isSuccess)
        #expect(try await f.payload(.teamPicture, "t1") == .empty)
    }

    @Test func aPictureTheServerCannotReadChangesNothing() async throws {
        let f = try await Self.fixture()
        await f.transport.stub(.method("POST"), with: try .fixture("team-picture-invalid-ws67.json", status: 500))
        #expect(await f.fetcher.run(.setPicture(teamId: "t1", jpeg: Data())).serverMessage == "Invalid image")
        #expect(try await f.payload(.teamPicture, "t1") == nil)
    }

    // MARK: What belongs to a team

    @Test func resourcesKeepTheServersOrderAndNames() async throws {
        let f = try await Self.fixture()
        await f.transport.stub(.pathSuffix("/teams/t1/resources"), with: try .fixture("team-resources-ws67.json"))
        await f.transport.stub(.pathSuffix("/teams/t2/resources"), with: try .fixture("team-resources-none-ws67.json"))

        let items = try #require(try await Self.answer(f, .teamResources, "t1", as: [TeamResourceItem].self))
        #expect(items.map(\.provider) == ["files", "collectives", "groupfolders"])
        #expect(items.map(\.providerName) == ["Files", "Collective", "Team folders"])
        #expect(items.first?.name == "ncmail-ws67 plans")
        #expect(items.first?.url?.hasPrefix("http://cloud.example.com/index.php/f/") == true)
        #expect(try await Self.answer(f, .teamResources, "t2", as: [TeamResourceItem].self) == [])
    }

    private static let folder = RequestMatcher.pathSuffix("/files/ncmail-ws67-guest/Plans")
    private static let share = RequestMatcher.method("POST") && .pathSuffix("/api/v1/shares")

    private static func folderFixture() async throws -> Fixture {
        let f = try await fixture()
        await f.transport.stub(.pathSuffix("/cloud/user"), with: try .fixture("current-user-ws67.json"))
        await f.transport.stub(.pathSuffix("/teams/t1/resources"), with: try .fixture("team-resources-ws67.json"))
        await f.transport.stub(.method("DELETE") && folder, with: .status(204))
        return f
    }

    @Test func aFolderIsMadeSharedAndListed() async throws {
        let f = try await Self.folderFixture()
        await f.transport.stub(.mkcol && Self.folder, with: .status(201))
        await f.transport.stub(Self.share, with: try .fixture("team-share-ws67.json"))

        #expect(await f.fetcher.run(.make(.folder(name: "Plans"), teamId: "t1")).isSuccess)

        let writes = await Self.writes(f)
        #expect(writes.map(\.httpMethod) == ["MKCOL", "POST"])
        #expect(
            try Self.body(writes[1])
                == .object([
                    "path": .string("/Plans"), "shareType": .int(7), "shareWith": .string("t1"),
                    "permissions": .int(31),
                ]))
        #expect(try await f.payload(.teamResources, "t1")?.isReady == true)
    }

    @Test func aFolderThatCannotBeSharedIsTakenAwayAgain() async throws {
        let f = try await Self.folderFixture()
        await f.transport.stub(.mkcol && Self.folder, with: .status(201))
        await f.transport.stub(Self.share, with: try .fixture("team-share-refused-ws67.json", status: 500))

        #expect(!(await f.fetcher.run(.make(.folder(name: "Plans"), teamId: "t1")).isSuccess))
        #expect(await Self.writes(f).map(\.httpMethod) == ["MKCOL", "POST", "DELETE"])
    }

    /// The folder that has the name is the user's own. It is neither shared nor deleted.
    @Test func aFolderThatIsThereAlreadyIsLeftAlone() async throws {
        let f = try await Self.folderFixture()
        await f.transport.stub(.mkcol && Self.folder, with: try .fixture("dav-folder-exists-ws67.xml", status: 405))

        guard case .failure(.server(405, _)) = await f.fetcher.run(.make(.folder(name: "Plans"), teamId: "t1")) else {
            Issue.record("expected 405")
            return
        }
        #expect(await Self.writes(f).map(\.httpMethod) == ["MKCOL"])
    }

    @Test func aCollectiveIsMadeByTheTeamsName() async throws {
        let f = try await Self.folderFixture()
        await f.transport.stubSequence(
            .method("POST") && .pathSuffix("/collectives"),
            [
                try .fixture("team-collective-ws67.json"),
                try .fixture("team-collective-again-ws67.json", status: 400),
            ])
        let command = TeamCommand.make(.collective(teamName: "ncmail-ws67 crew"), teamId: "t1")
        #expect(await f.fetcher.run(command).isSuccess)
        #expect(
            try Self.body(try #require(await Self.writes(f).first)) == .object(["name": .string("ncmail-ws67 crew")]))
        #expect(await f.fetcher.run(command).serverMessage == "Collective already exists.")
    }

    /// The answers follow the source of nextcloud/spreed: the development server has no Talk to record.
    @Test("a conversation takes the team in, or goes away again", arguments: [200, 404])
    func conversation(sharing: Int) async throws {
        let f = try await Self.folderFixture()
        await f.transport.stub(
            .method("POST") && .pathSuffix("/api/v4/room"),
            with: .json(
                #"{"ocs":{"meta":{"status":"ok","statuscode":200,"message":"OK"},"data":{"token":"abcd1234","type":2,"displayName":"Plans","participantType":1,"objectType":""}}}"#,
                status: 201))
        await f.transport.stub(.pathSuffix("/room/abcd1234/participants"), with: .json("{}", status: sharing))
        await f.transport.stub(.method("DELETE") && .pathSuffix("/room/abcd1234"), with: .json("{}"))

        let outcome = await f.fetcher.run(.make(.conversation(name: "Plans"), teamId: "t1"))

        #expect(outcome.isSuccess == (sharing == 200))
        let writes = await Self.writes(f)
        try #require(writes.map(\.httpMethod) == ["POST", "POST"] + (sharing == 200 ? [] : ["DELETE"]))
        #expect(try Self.body(writes[0]) == .object(["roomName": .string("Plans"), "roomType": .int(2)]))
        #expect(
            try Self.body(writes[1]) == .object(["newParticipant": .string("t1"), "source": .string("circles")]))
    }

    // MARK: Who can be added

    @Test func oneSearchFindsUsersGroupsAndTeams() async throws {
        let f = try await Self.fixture()
        await f.transport.stub(.pathSuffix("/sharees"), with: try .fixture("team-candidates-ws67.json"))
        let found = try #require(try await Self.answer(f, .teamCandidates, "ncmail", as: [TeamCandidate].self))
        #expect(found.map(\.type) == [.user, .team])
        #expect(found.last?.name == "ncmail-ws67 crew" && found.last?.detail == "Team owned by admin")

        let query = try #require(await f.transport.requests.last?.url?.query)
        for type in [0, 1, 4, 6, 7] { #expect(query.contains("shareType%5B%5D=\(type)")) }
        #expect(query.contains("lookup=false"))
    }

    @Test func aUserElsewhereSaysWhetherTheServerIsTrusted() async throws {
        let f = try await Self.fixture()
        await f.transport.stub(.pathSuffix("/sharees"), with: try .fixture("team-candidates-remote-ws67.json"))
        let found = try #require(try await Self.answer(f, .teamCandidates, "sookie", as: [TeamCandidate].self))
        #expect(found.map(\.isRemote) == [false, true])
        #expect(found.map(\.type) == [.mail, .user])
        #expect(found.last?.isTrusted == false && found.last?.name == "sookie")
    }

    @Test func nothingTypedAsksForRecommendations() async throws {
        let f = try await Self.fixture()
        await f.transport.stub(
            .pathSuffix("/sharees_recommended"), with: try .fixture("team-candidates-recommended-ws67.json"))
        #expect(try await Self.answer(f, .teamCandidates, "", as: [TeamCandidate].self)?.isEmpty == false)
    }

    // MARK: Groups

    @Test func groupsAreAskedForByUserIdAndMembersByAnyName() async throws {
        let f = try await Self.fixture()
        await f.transport.stub(.pathSuffix("/cloud/user"), with: try .fixture("current-user-ws67.json"))
        await f.transport.stub(
            .pathSuffix("/cloud/users/ncmail-ws67-guest/groups/details"), with: try .fixture("user-groups-ws67.json"))
        await f.transport.stub(.pathContains("/cloud/groups/"), with: try .fixture("group-members-ws67.json"))

        let groups = try #require(
            try await Self.answer(f, .userGroups, ServerResultKind.teamsKey, as: [UserGroup].self))
        #expect(groups == [UserGroup(id: "ncmail ws67 A+B %/x", name: "Crew", count: 1)])

        #expect(try await Self.answer(f, .groupMembers, groups[0].id, as: [String].self) == ["ncmail-ws67-guest"])
        // Recorded with this address; escaped once, the server does not find the group.
        #expect(
            await f.transport.requests.last?.url?.absoluteString
                .hasSuffix("/cloud/groups/ncmail%2520ws67%2520A%252BB%2520%2525%252Fx/users") == true)
    }

    @Test func aGroupTheLoginIsNotInFails() async throws {
        let f = try await Self.fixture()
        await f.transport.stub(
            .pathContains("/cloud/groups/"), with: try .fixture("group-members-refused-ws67.json", status: 403))
        #expect(try await Self.answer(f, .groupMembers, "admin", as: [String].self) == nil)
        #expect(try await f.payload(.groupMembers, "admin") == .failed("forbidden"))
    }

    // MARK: Related items

    private static let related = RequestMatcher.pathSuffix("/related_resources/related/account")

    private static func check(_ f: Fixture, capabilities: String = #"{"circles":{}}"#) async throws {
        try await f.seeded.store.save(
            serverSnapshot: ServerSnapshotRecord(
                loginId: f.loginId, serverVersion: "36.0.0", apps: [], capabilitiesJSON: capabilities, checkedAt: 1))
    }

    /// The recorded 404: the app is not on the development server.
    @Test func withoutTheAppNothingShowsAndItIsAskedOnce() async throws {
        let f = try await Self.fixture()
        try await Self.check(f)
        await f.transport.stub(Self.related, with: try .fixture("related-missing-ws67.json", status: 404))

        for user in ["alice", "bob"] {
            await f.fetcher.request(kind: .relatedItems, key: user)
            await f.fetcher.settle()
            #expect(try await f.payload(.relatedItems, user) == .empty)
        }
        #expect(await f.transport.sendCount == 1)

        // An administrator added it: the next server check starts afresh.
        try await Self.check(f)
        await f.fetcher.request(kind: .relatedItems, key: "bob", force: true)
        await f.fetcher.settle()
        #expect(await f.transport.sendCount == 2)
    }

    @Test func aServerWithoutTeamsIsNotAsked() async throws {
        let f = try await Self.fixture()
        try await Self.check(f, capabilities: "{}")
        await f.fetcher.request(kind: .relatedItems, key: "alice")
        await f.fetcher.settle()
        #expect(try await f.payload(.relatedItems, "alice") == .empty)
        #expect(await f.transport.sendCount == 0)
    }

    /// Recorded on Nextcloud 35 with Talk, Calendar and Deck.
    @Test func whatTwoPeopleShareIsNamedAndLinked() async throws {
        let f = try await Self.fixture()
        for type in ["talk", "calendar", "deck"] {
            await f.transport.stub(
                Self.related && RequestMatcher(type) { $0.url?.query?.contains("resourceType=\(type)") == true },
                with: try .fixture("related-\(type)-ws69.json"))
        }
        let found = try #require(try await Self.answer(f, .relatedItems, "alice", as: RelatedItems.self))
        #expect(found.talk.map(\.title) == ["ws69 group talk"])
        #expect(found.calendar.map(\.title) == ["Personal"])
        #expect(found.deck.map(\.title) == ["ws69 board"])
        #expect(found.deck.first?.url == "https://cloud.example.com/apps/deck/#/board/2")
        #expect(found.calendar.first?.detail == "Calendar \"Personal\"")
    }

    /// The items follow `RelatedResource::cleanData` in the source of nextcloud/related_resources.
    @Test func oneKindThatFailsDoesNotHideTheOthers() async throws {
        let f = try await Self.fixture()
        func kind(_ type: String) -> RequestMatcher {
            Self.related && RequestMatcher(type) { $0.url?.query?.contains("resourceType=\(type)") == true }
        }
        let item = #"""
            {"ocs":{"meta":{"status":"ok","statuscode":200,"message":"OK"},"data":[{"providerId":"talk","itemId":"abcd","title":"Festival","subtitle":"Talk",
            "tooltip":"Talk conversation \"Festival\"","icon":"","preview":"","url":"https://cloud.example.com/call/abcd",
            "score":1,"improvements":[]}]}}
            """#
        await f.transport.stub(kind("talk"), with: .json(item))
        await f.transport.stub(
            kind("calendar"),
            with: .json(#"{"ocs":{"meta":{"status":"ok","statuscode":200,"message":"OK"},"data":[]}}"#))
        await f.transport.stub(kind("deck"), with: .status(400))

        let found = try #require(try await Self.answer(f, .relatedItems, "alice", as: RelatedItems.self))
        #expect(found.talk.map(\.title) == ["Festival"])
        #expect(found.talk.first?.url == "https://cloud.example.com/call/abcd")
        #expect(found.calendar.isEmpty && found.deck.isEmpty)
    }
}
