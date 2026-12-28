// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// The Teams gate, the team and member reading over the WS-37 recordings, web Contacts'
/// permission rules, and "Shared items".
@Suite("Teams listing")
@MainActor
struct TeamsListingTests {
    private static let identity = ServerIdentity(serverURL: "https://cloud.example.com", loginName: "admin")

    private static func row(_ payload: String) -> ServerResultRecord {
        ServerResultRecord(
            loginId: 1, kind: "teams", key: ServerResultKind.teamsKey, payloadJSON: payload, fetchedAt: 1)
    }

    /// The recorded objects under `ocs.data`, each as JSON text.
    private static func recorded(_ fixture: String) throws -> [[String: Any]] {
        let root = try #require(
            try JSONSerialization.jsonObject(with: try FixtureBytes.data(fixture)) as? [String: Any])
        let data = (root["ocs"] as? [String: Any])?["data"]
        return try #require(data as? [[String: Any]])
    }

    private static func text(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    /// The recorded team and members, with the singleIds and the login's level set apart —
    /// the recorder scrubs every id to the same token, which would make everyone "me".
    static func team(myLevel: Int, config: Int = 0) throws -> TeamSummary {
        let (record, members) = try rows(myLevel: myLevel, config: config)
        return TeamSummary(record: record, members: members)
    }

    static func rows(myLevel: Int, config: Int = 0) throws -> (TeamRecord, [TeamMemberRecord]) {
        var circle = try #require(try recorded("circles.json").first)
        var initiator = try #require(circle["initiator"] as? [String: Any])
        initiator["level"] = myLevel
        initiator["singleId"] = "me"
        circle["initiator"] = initiator
        circle["config"] = config
        let members = try recorded("circle-members-ws37.json").enumerated().map { index, raw in
            var member = raw
            member["id"] = "m\(index)"
            member["singleId"] =
                member["userId"] as? String == "admin" && member["userType"] as? Int == 1 ? "me" : "s\(index)"
            return TeamMemberRecord(
                teamId: 1, userId: "\(index)", displayName: member["displayName"] as? String,
                rawJSON: try text(member))
        }
        let record = TeamRecord(
            id: 1, loginId: 1, remoteId: "t1", displayName: circle["displayName"] as? String ?? "",
            rawJSON: try text(circle),
            fetchedAt: 1)
        return (record, members)
    }

    // MARK: The gate

    @Test func nothingShowsWithoutAReadyTeamsRow() {
        #expect(!TeamsGate.isAvailable(nil), "never answered: hidden")
        #expect(!TeamsGate.isAvailable(Self.row(#"{"status":"empty"}"#)), "no Circles app: hidden")
        #expect(!TeamsGate.isAvailable(Self.row(#"{"status":"failed","error":"transport"}"#)), "failure: hidden")
        #expect(TeamsGate.isAvailable(Self.row(#"{"status":"ready","data":{"count":0}}"#)), "Circles, no teams: shown")
    }

    @Test func theModelShowsNoTeamWhileTheRowSaysCirclesIsAbsent() async throws {
        let store = try MailStore.inMemory()
        let loginId = try #require(try await store.ensureLogin(Self.identity).id)
        // A team left in the table by an earlier answer must not leak through the gate.
        try await store.replaceTeams(
            [TeamRecord(loginId: loginId, remoteId: "t1", displayName: "Stale", fetchedAt: 1)], loginId: loginId)
        try await store.upsert(
            serverResult: ServerResultRecord(
                loginId: loginId, kind: ServerResultKind.teams.rawValue, key: ServerResultKind.teamsKey,
                payloadJSON: #"{"status":"empty"}"#, fetchedAt: 1))
        let model = TeamsModel(
            sessionId: AccountSession.identifier(server: Self.identity.serverURL, loginName: "admin"), store: store,
            fetcher: { nil })
        model.start()
        try await Self.waitUntil { model.loginId != nil }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!model.isAvailable)
        #expect(model.teams.isEmpty)

        try await store.upsert(
            serverResult: ServerResultRecord(
                loginId: loginId, kind: ServerResultKind.teams.rawValue, key: ServerResultKind.teamsKey,
                payloadJSON: #"{"status":"ready","data":{"count":1}}"#, fetchedAt: 2))
        try await Self.waitUntil { model.isAvailable }
        #expect(model.teams.map(\.name) == ["Stale"])
    }

    @Test func aLoginThatComesLaterOrComesAgainShowsItsTeams() async throws {
        let store = try MailStore.inMemory()
        let model = TeamsModel(
            sessionId: AccountSession.identifier(server: Self.identity.serverURL, loginName: "admin"), store: store,
            fetcher: { nil })
        model.start()
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.loginId == nil)
        func signIn(_ team: String) async throws {
            let loginId = try #require(try await store.ensureLogin(Self.identity).id)
            try await store.replaceTeams(
                [TeamRecord(loginId: loginId, remoteId: team, displayName: team, fetchedAt: 1)], loginId: loginId)
            try await store.upsert(
                serverResult: ServerResultRecord(
                    loginId: loginId, kind: ServerResultKind.teams.rawValue, key: ServerResultKind.teamsKey,
                    payloadJSON: #"{"status":"ready","data":{"count":1}}"#, fetchedAt: 1))
        }
        try await signIn("first")
        try await Self.waitUntil { model.teams.map(\.name) == ["first"] }

        try await store.deleteLogin(Self.identity)
        try await Self.waitUntil { model.loginId == nil && model.teams.isEmpty && !model.isAvailable }
        // Takes the row's old number, so that the next one is another.
        _ = try await store.ensureLogin(ServerIdentity(serverURL: Self.identity.serverURL, loginName: "alice"))
        try await signIn("second")
        try await Self.waitUntil { model.teams.map(\.name) == ["second"] }
    }

    private static func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }

    // MARK: Reading the recordings

    @Test func theRecordedTeamAndMembersRead() throws {
        let team = try Self.team(myLevel: 9)
        #expect(team.name == "Fixture Team")
        #expect(team.isOwner)
        #expect(team.webURL(server: nil) != nil)
        // Owner first; the group (userType 16, based on a group) reads as a group.
        #expect(team.members.first?.levelValue == 9)
        let kinds = Dictionary(team.members.map { ("\($0.kind)", $0.userId) }, uniquingKeysWith: { first, _ in first })
        #expect(kinds["group"] == "admin")
        #expect(kinds["mail"] == "user@example.com")
        #expect(team.members.allSatisfy { $0.status == "Member" })
    }

    // MARK: Permissions (web Contacts' rules)

    @Test func theOwnerManagesEveryoneButCannotLeaveOrDemoteThemselves() throws {
        let team = try Self.team(myLevel: 9)
        let me = try #require(team.members.first { team.isSelf($0) })
        let other = try #require(team.members.first { !team.isSelf($0) })
        #expect(team.canEditSettings && team.canDelete && !team.canLeave)
        #expect(!team.canChangeLevel(of: me))
        #expect(!team.canRemove(me))
        #expect(team.canRemove(other))
        #expect(team.availableLevels(for: other) == [.moderator, .admin, .owner])
    }

    @Test func aModeratorManagesMembersButNotSettings() throws {
        let team = try Self.team(myLevel: 4)
        let other = try #require(team.members.first { !team.isSelf($0) && $0.levelValue == 1 })
        #expect(team.canManageMembers)
        #expect(!team.canEditSettings && !team.canDelete && team.canLeave)
        #expect(team.availableLevels(for: other).isEmpty, "a moderator can only set member, which it already is")
        #expect(!team.canChangeLevel(of: other))
        #expect(team.canRemove(other))
        let owner = try #require(team.members.first { $0.levelValue == 9 })
        #expect(!team.canRemove(owner))
    }

    @Test func anAdminMayMakeAdmins() throws {
        let team = try Self.team(myLevel: 8)
        let other = try #require(team.members.first { !team.isSelf($0) && $0.levelValue == 1 })
        #expect(team.availableLevels(for: other) == [.moderator, .admin])
    }

    @Test func aMemberManagesNothingUnlessMembersMayInvite() throws {
        let plain = try Self.team(myLevel: 1)
        #expect(!plain.canManageMembers && !plain.canEditSettings && plain.canLeave)
        let friendly = try Self.team(myLevel: 1, config: TeamConfig.friend.rawValue)
        #expect(friendly.canManageMembers)
    }

    /// The recorded lists of WS-67, one team each.
    private static func recordedTeam(_ fixture: String, members: [TeamMemberRecord] = []) throws -> TeamSummary {
        // As the mirror keeps it: without the password.
        let circle = try #require(try recorded(fixture).first)
        var kept = circle
        if var settings = circle["settings"] as? [String: Any], settings.removeValue(forKey: "password_single") != nil {
            settings["hasPassword"] = true
            kept["settings"] = settings
        }
        return TeamSummary(
            record: TeamRecord(
                id: 1, loginId: 1, remoteId: "t1", displayName: circle["displayName"] as? String ?? "",
                rawJSON: try text(kept), fetchedAt: 1),
            members: members)
    }

    // MARK: Joining

    @Test func aVisibleTeamCanBeJoinedOnceAndAWaitingRequestCannot() throws {
        let visible = try Self.recordedTeam("teams-visible-ws67.json")
        #expect(visible.standing == .outside && visible.canJoin)
        #expect(!visible.isMember && !visible.canManageMembers && !visible.canLeave && !visible.canEditSettings)

        let pending = try Self.recordedTeam("teams-pending-ws67.json")
        #expect(pending.standing == .requesting && !pending.canJoin && !pending.isMember)
        #expect(!pending.canManageMembers)

        let own = try Self.recordedTeam("teams-own-ws67.json")
        #expect(own.standing == .member && !own.canJoin)
    }

    /// The friend option lets members invite, and nobody else.
    @Test func whoIsNotInTheTeamNeverManagesIt() throws {
        let (record, members) = try Self.rows(myLevel: 0, config: TeamConfig.friend.rawValue)
        #expect(!TeamSummary(record: record, members: members).canManageMembers)
    }

    @Test func aTeamThatIsNotOpenCannotBeAskedButAnInvitationCanBeAccepted() throws {
        func team(_ status: String, config: Int) throws -> TeamSummary {
            let raw: [String: Any] = ["config": config, "initiator": ["level": 0, "status": status]]
            return TeamSummary(
                record: TeamRecord(
                    id: 1, loginId: 1, remoteId: "t1", displayName: "T", rawJSON: try Self.text(raw), fetchedAt: 1),
                members: [])
        }
        #expect(try !team("", config: TeamConfig.visible.rawValue).canJoin)
        #expect(try team("", config: 24).canJoin)
        #expect(try team("Invited", config: 0).standing == .invited && team("Invited", config: 0).canJoin)
    }

    @Test func ownTeamsComeFirstByLevelThenByName() throws {
        func team(_ name: String, level: Int) throws -> TeamSummary {
            let raw: [String: Any] = level == 0 ? [:] : ["initiator": ["level": level, "status": "Member"]]
            return TeamSummary(
                record: TeamRecord(
                    id: 1, loginId: 1, remoteId: name, displayName: name, rawJSON: try Self.text(raw), fetchedAt: 1),
                members: [])
        }
        let teams = [
            try team("Visible", level: 0), try team("Zoo", level: 1), try team("Bee", level: 9),
            try team("Ant", level: 1),
        ]
        #expect(teams.sorted(by: TeamSummary.precedes).map(\.name) == ["Bee", "Ant", "Zoo", "Visible"])
    }

    // MARK: Links

    /// Before Nextcloud 36 the server gives only the path of a team's page.
    @Test func aLinkIsCompleteAndOnlyForTheWeb() throws {
        let server = try #require(URL(string: "https://cloud.example.com/nc"))
        #expect(
            WebAddress.url("/nc/index.php/apps/contacts/circle/x", on: server)?.absoluteString
                == "https://cloud.example.com/nc/index.php/apps/contacts/circle/x")
        #expect(WebAddress.url("https://other.example/x", on: server)?.host() == "other.example")
        for bad in ["javascript:alert(1)", "file:///etc/passwd", "", nil] {
            #expect(WebAddress.url(bad, on: server) == nil)
        }
        #expect(WebAddress.url("/x", on: nil) == nil)
    }

    // MARK: Settings

    @Test func settingsSendOnlyWhatChanged() throws {
        let team = try Self.team(myLevel: 9)
        var draft = TeamSettingsDraft(team)
        #expect(draft.commands(for: team).isEmpty)
        draft.name = " Renamed "
        draft.description = "About"
        draft.config = [.visible, .open]
        draft.picture = .set(Data([1]))
        #expect(
            draft.commands(for: team) == [
                .rename(teamId: "t1", name: "Renamed"), .setDescription(teamId: "t1", description: "About"),
                .setConfig(teamId: "t1", config: 24), .setPicture(teamId: "t1", jpeg: Data([1])),
            ])
    }

    @Test("a name needs three characters", arguments: [("ab", true), ("  ab ", true), ("abc", false), ("Öl1", false)])
    func nameLength(name: String, isTooShort: Bool) throws {
        var draft = TeamSettingsDraft(try Self.team(myLevel: 9))
        draft.name = name
        #expect(draft.isNameTooShort == isTooShort && draft.isValid == !isTooShort)
    }

    @Test func onePasswordIsSetBeforeItIsSwitchedOn() throws {
        let team = try Self.team(myLevel: 9)
        var draft = TeamSettingsDraft(team)
        draft.enforcesPassword = true
        draft.usesOnePassword = true
        #expect(!draft.isValid, "there is no password yet")
        draft.password = "fixture"
        #expect(draft.isValid)
        #expect(
            draft.commands(for: team) == [
                .setSetting(teamId: "t1", .enforcePassword, value: "true"),
                .setSetting(teamId: "t1", .password, value: "fixture"),
                .setSetting(teamId: "t1", .onePassword, value: "true"),
            ])
    }

    @Test func passwordsThatAreSetAreKeptOrSwitchedOffTogether() throws {
        let team = try Self.recordedTeam("teams-own-ws67.json")
        #expect(team.enforcesPassword && team.usesOnePassword && team.hasPassword)
        var draft = TeamSettingsDraft(team)
        #expect(draft.isValid && draft.commands(for: team).isEmpty)
        draft.enforcesPassword = false
        #expect(
            draft.commands(for: team) == [
                .setSetting(teamId: "t1", .enforcePassword, value: "false"),
                .setSetting(teamId: "t1", .onePassword, value: "false"),
            ])
    }

    // MARK: Adding members

    private static func members() throws -> [TeamMemberRecord] {
        try recorded("team-members-ws67.json").enumerated().map { index, raw in
            TeamMemberRecord(
                teamId: 1, userId: "\(index)", displayName: raw["displayName"] as? String, rawJSON: try text(raw))
        }
    }

    @Test func whoIsInTheTeamIsNotOffered() throws {
        let team = try Self.recordedTeam("teams-own-ws67.json", members: try Self.members())
        let found = [
            TeamCandidate(id: "ncmail-ws67-guest", type: .user, name: "Guest"),
            // The server names a group member by the group's title; the id is in what it is based on.
            TeamCandidate(id: "ncmail ws67 A+B %/x", type: .group, name: "Crew"),
            TeamCandidate(id: "User@Example.com", type: .mail, name: "U"),
            TeamCandidate(id: "t1", type: .team, name: "Itself"),
            TeamCandidate(id: "bob", type: .user, name: "Bob"),
            TeamCandidate(id: "Crew", type: .group, name: "Another group"),
        ]
        #expect(TeamCandidates.offered(found, for: team).map(\.id) == ["bob", "Crew"])
        #expect(TeamCandidates.missing(found.dropLast(3), in: team).isEmpty)
        #expect(TeamCandidates.missing([found[0], found[4]], in: team).map(\.name) == ["Bob"])
    }

    @Test func usersElsewhereNeedAFederatedTeamAndATrustedServer() throws {
        let trusted = TeamCandidate(id: "s@a.example", type: .user, name: "S", isRemote: true)
        let stranger = TeamCandidate(id: "t@b.example", type: .user, name: "T", isRemote: true, isTrusted: false)
        let closed = try Self.team(myLevel: 9)
        #expect(TeamCandidates.offered([trusted, stranger], for: closed).isEmpty)
        let open = try Self.team(myLevel: 9, config: TeamConfig.federated.rawValue)
        #expect(TeamCandidates.offered([trusted, stranger], for: open) == [trusted])
    }

    // MARK: What belongs to a team

    @Test func eachThingIsOfferedOnlyWithItsApp() {
        #expect(TeamResourceKind.offered { _ in false } == [.folder])
        #expect(TeamResourceKind.offered { $0 == .collectives } == [.folder, .collective])
        #expect(TeamResourceKind.offered { $0 == .teamCalendar } == [.folder, .calendar])
        // Talk without the right to make conversations is not enough.
        #expect(TeamResourceKind.offered { $0 == .talk } == [.folder])
        #expect(TeamResourceKind.offered { $0 == .talkRoomCreation } == [.folder, .conversation])
    }

    @Test("the sheet names the team", arguments: TeamResourceKind.allCases)
    func explanation(kind: TeamResourceKind) {
        #expect(kind.explanation(team: "Kitchen crew").contains("Kitchen crew"))
    }

    @Test func aFoldersNameStaysInOneFolder() {
        for name in ["a/b", "..", ".", " ", ""] { #expect(!TeamResourceKind.folder.isValid(name)) }
        #expect(TeamResourceKind.folder.isValid("Plans") && TeamResourceKind.calendar.isValid("a/b"))
    }

    @Test func resourcesAreGroupedAsTheServerNamesThem() {
        func item(_ id: String, _ provider: String, _ name: String) -> TeamResourceItem {
            TeamResourceItem(itemId: id, name: id, provider: provider, providerName: name)
        }
        let groups = TeamResourceGroup.groups([
            item("1", "files", "Dateien"), item("2", "deck", "Deck"), item("3", "files", "Dateien"),
        ])
        #expect(groups.map(\.name) == ["Dateien", "Deck"])
        #expect(groups[0].items.map(\.itemId) == ["1", "3"])
    }

    @Test func aTeamsCalendarsAreTheOnesSharedWithIt() {
        func calendar(_ url: String, _ principal: String) throws -> CalendarRecord {
            var record = CalendarRecord(loginId: 1, url: url, fetchedAt: 1)
            record.sharesJSON = String(
                decoding: try JSONEncoder().encode([
                    CalendarShare(principal: principal, displayName: nil, canWrite: false)
                ]), as: UTF8.self)
            return record
        }
        #expect(throws: Never.self) {
            let calendars = [
                try calendar("/a", "principal:principals/circles/t1"),
                try calendar("/b", "principal:principals/circles/t2"),
                try calendar("/c", "principal:principals/users/t1"),
            ]
            #expect(TeamCalendars.shared(with: "t1", among: calendars).map(\.url) == ["/a"])
        }
    }

    // MARK: Refusals

    @Test func aRefusalSaysWhatToDo() {
        func words(_ error: MailError, _ command: TeamCommand = .join(teamId: "t")) -> String {
            TeamsModel.sentence(for: error, after: command)
        }
        #expect(words(.server(status: 400, message: "Collective already exists.")) == "Collective already exists.")
        #expect(words(.server(status: 500, message: "Internal Server Error\nCircle not found")) == "Circle not found")
        #expect(
            words(.server(status: 405, message: nil), .make(.folder(name: "Plans"), teamId: "t")).contains("“Plans”"))
        #expect(words(.forbidden) != words(.server(status: 500, message: nil)))
    }

    // MARK: Groups

    @Test func groupMembersGetTheirNamesFromTheServersAddressBook() throws {
        let card = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:sookie\r\nFN:Sookie St. James\r\nEND:VCARD\r\n"
        let entry = try #require(
            ContactEntry(
                record: ContactRecord(
                    id: 1, addressBookId: 1, href: "/s.vcf", uid: "sookie", vcard: card, syncedAt: 0)))
        let people = UserGroupMembers.named(["sookie", "luke"], entries: [entry])
        #expect(people.map(\.name) == ["luke", "Sookie St. James"])
    }

    // MARK: Shared items

    @Test func sharedItemsApplyToOtherUsersOfTheSystemAddressBook() {
        let system = AddressBookRecord(
            loginId: 1, url: "https://x.example/remote.php/dav/addressbooks/users/admin/z-server-generated--system/",
            isReadOnly: true)
        let own = AddressBookRecord(
            loginId: 1, url: "https://x.example/remote.php/dav/addressbooks/users/admin/contacts/")
        let alice = ContactRecord(addressBookId: 1, href: "/a.vcf", uid: "alice", vcard: "", syncedAt: 0)
        let me = ContactRecord(addressBookId: 1, href: "/m.vcf", uid: "Admin", vcard: "", syncedAt: 0)
        #expect(SharedItemsScope.userId(of: alice, book: system, loginName: "admin") == "alice")
        #expect(SharedItemsScope.userId(of: me, book: system, loginName: "admin") == nil)
        #expect(SharedItemsScope.userId(of: alice, book: own, loginName: "admin") == nil)
    }

    @Test func sharedItemsReadTheirRow() throws {
        let payload = #"""
            {"status":"ready","data":[{"id":"19","name":"a.eml","path":"/a.eml","itemType":"file","mimeType":"message/rfc822","fileId":273,"time":1791128490,"direction":"outgoing"},{"id":"3","name":"Docs","path":"/Docs","itemType":"folder","mimeType":"httpd/unix-directory","fileId":12,"time":5,"direction":"incoming"}]}
            """#
        let items = try #require(SharedItem.items(Self.row(payload)))
        #expect(items.map(\.name) == ["a.eml", "Docs"])
        #expect(items[1].isFolder && items[1].isIncoming)
        #expect(
            items[0].webURL(server: try #require(URL(string: "https://cloud.example.com")))?.absoluteString
                == "https://cloud.example.com/index.php/f/273")
        #expect(SharedItem.items(Self.row(#"{"status":"empty"}"#)) == [])
        #expect(SharedItem.items(Self.row(#"{"status":"failed","error":"x"}"#)) == nil)
        #expect(SharedItem.items(nil) == nil)
    }
}
