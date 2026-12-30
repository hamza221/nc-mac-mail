// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import SwiftUI
import Testing

@testable import NextcloudMail

/// Says when there is time for a request. A laptop with its lid closed wakes for some seconds every few
/// minutes, and a request that is out when it goes back to sleep fails.
@MainActor
private final class Wakefulness {
    private var offset: Duration
    private var wokeAt: ContinuousClock.Instant?
    private let start = (ContinuousClock.now, SuspendingClock.now)

    init() { offset = .zero }

    private func look() {
        let now = (ContinuousClock.now, SuspendingClock.now)
        let asleep = (now.0 - start.0) - (now.1 - start.1)
        if asleep - offset > .seconds(1) { wokeAt = now.0 }
        offset = asleep
    }

    /// At once on a Mac that never slept meanwhile, else in the first seconds after it woke.
    func moment() async {
        look()
        while let wokeAt, ContinuousClock.now - wokeAt > .seconds(4) {
            try? await Task.sleep(for: .milliseconds(100), clock: .suspending)
            look()
        }
    }
}

/// Teams in the app's real window, with its real engines, against a live server. Off unless asked for. What
/// it makes is called `ws67-live…` and deleted again; the pictures go to `ncmail-teams-live` in the sandbox's
/// temporary directory:
///
/// ```
/// TEST_RUNNER_NCMAIL_LIVE_TEAMS=http://nextcloud.local TEST_RUNNER_NCMAIL_LIVE_USER=admin \
///   TEST_RUNNER_NCMAIL_LIVE_PASSWORD=admin TEST_RUNNER_NCMAIL_LIVE_SECOND_USER=alice \
///   TEST_RUNNER_NCMAIL_LIVE_SECOND_PASSWORD=alice TEST_RUNNER_NCMAIL_LIVE_THIRD_USER=user2 \
///   xcodebuild … test -only-testing:NextcloudMailTests/TeamsAppLiveTests
/// ```
@Suite(
    "Teams in the app against a live server", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCMAIL_LIVE_TEAMS"] != nil))
@MainActor
struct TeamsAppLiveTests {
    private let environment = ProcessInfo.processInfo.environment
    private let wake = Wakefulness()

    /// Somebody else on the same server, without a window.
    private struct Other {
        let client: MailClient
        let fetcher: ServerResultFetcher
        let store: MailStore
        let loginId: Int64

        init(_ server: URL, _ name: String, _ password: String) async throws {
            store = try MailStore.inMemory()
            let identity = ServerIdentity(serverURL: server, loginName: name)
            loginId = try #require(try await store.ensureLogin(identity).id)
            client = MailClient(server: server, credentials: BasicCredentials(loginName: name, appPassword: password))
            fetcher = ServerResultFetcher(store: store, client: client, identity: identity)
        }

        /// The row, asked for and waited for.
        func row(_ kind: ServerResultKind, _ key: String) async throws -> ServerResultRecord? {
            await fetcher.request(kind: kind, key: key, force: true)
            for _ in 0..<100 {
                if let row = try await store.serverResult(kind: kind.rawValue, key: key, loginId: loginId) {
                    return row
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            return nil
        }

        func team(_ id: String) async throws -> TeamSummary? {
            guard let record = try await store.teams(loginId: loginId).first(where: { $0.remoteId == id }) else {
                return nil
            }
            return TeamSummary(record: record, members: try await store.teamMembers(teamId: record.id ?? 0))
        }
    }

    /// Until it holds, in time the Mac was awake: a laptop with its lid closed sleeps between two answers.
    private func awake(_ condition: @MainActor () async throws -> Bool, limit: Duration = .seconds(10)) async -> Bool {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: limit)
        while clock.now < deadline {
            if (try? await condition()) == true { return true }
            try? await Task.sleep(for: .milliseconds(100), clock: clock)
        }
        return false
    }

    private func run(_ other: Other, _ command: TeamCommand) async -> CommandOutcome {
        await wake.moment()
        return await other.fetcher.run(command)
    }

    private func send(_ live: Live, _ command: TeamCommand) async -> String? {
        await wake.moment()
        return await live.teams.perform(command)
    }

    private func save(_ window: NSWindow, _ name: String) async throws {
        try await Task.sleep(for: .seconds(2))
        let folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-teams-live")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(try ShellHost.image(of: window).representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    @Test func aTeamsWholeLife() async throws {
        let server = try #require(environment["NCMAIL_LIVE_TEAMS"].flatMap(URL.init(string:)))
        let name = try #require(environment["NCMAIL_LIVE_USER"])
        let password = try #require(environment["NCMAIL_LIVE_PASSWORD"])
        let account = AccountSession(
            server: server, credentials: Credentials(server: server, loginName: name, appPassword: password))
        let store = try MailStore.inMemory()
        // As the account setup does before it adds the account.
        try await store.ensureLogin(account.identity)
        let session = AppSession(store: store, initialTheme: .nextcloud, accounts: [account])
        session.connectCalendarToEngines()
        defer { session.engine.stopAll() }
        let updater = AppUpdater(defaults: try #require(UserDefaults(suiteName: "ncmail-live-teams")))
        let controller = NSHostingController(
            rootView: RootSplitView(session: session).environment(session).environment(updater)
                .ncTheme(.nextcloud))
        controller.sceneBridgingOptions = .all
        let window = OffScreenWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_300, height: 860),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentViewController = controller
        window.setContentSize(CGSize(width: 1_300, height: 860))
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        defer { window.close() }

        session.engine.start(accounts: [account])
        await session.calendar.load()
        #expect(await awake({ session.calendar.catalog.hasCalendars }, limit: .seconds(60)))
        let teams = TeamsModels.model(account.id, session: session)
        #expect(await awake({ teams.isAvailable }, limit: .seconds(60)))
        let loginId = try #require(teams.loginId)
        #expect(await awake({ session.calendar.features.has(.collectives, loginId: loginId) }, limit: .seconds(60)))

        // An apostrophe and an ampersand: the collective is found by the server's version of the name.
        let title = "ws67-live O'Neil & Co \(UUID().uuidString.prefix(6))"
        await wake.moment()
        let created = await teams.create(name: title, isLocal: false)
        #expect(created.failure == nil)
        let id = try #require(created.id)
        let dav = DAVClient(server: server, credentials: BasicCredentials(loginName: name, appPassword: password))
        let live = Live(
            id: id, title: title, server: server, name: name, teams: teams, session: session, dav: dav,
            client: MailClient(server: server, credentials: BasicCredentials(loginName: name, appPassword: password)))
        do {
            session.navigation.select(.contacts(sessionId: account.id, scope: .team(id)))
            try await settings(live)
            try await joining(live, window: window)
            try await adding(live)
            try await making(live, window: window)
            try await groupsAndRelated(live)
        } catch {
            await cleanUp(live, store: store)
            throw error
        }
        await cleanUp(live, store: store)
        #expect(teams.team(id) == nil)
    }

    private struct Live {
        let id: String
        let title: String
        let server: URL
        let name: String
        let teams: TeamsModel
        let session: AppSession
        let dav: DAVClient
        let client: MailClient

        @MainActor
        func team() throws -> TeamSummary { try #require(teams.team(id)) }
    }

    /// What the settings sheet saves, a picture from Files included.
    private func settings(_ live: Live) async throws {
        let png = try #require(TeamsScene.picture())
        let loginId = try #require(live.teams.loginId)
        let root = live.dav.davRoot.appending(path: "files/\(live.name)/ws67-live-picture.jpg")
        await wake.moment()
        try await live.dav.put(root, data: png, contentType: "image/jpeg", createOnly: true)
        let files = try #require(live.session.engine.files(sessionId: live.teams.sessionId))
        let entry = FilesEntry(
            path: "/ws67-live-picture.jpg", name: "ws67-live-picture.jpg", isFolder: false, mime: "image/jpeg",
            size: Int64(png.count), modifiedAt: nil, fileId: nil, hasPreview: nil)
        var fromFiles: Data?
        await wake.moment()
        let refusal = await FilesActions.insertImage(
            entry, sync: files, store: live.teams.store, loginId: loginId
        ) { fromFiles = try? Data(contentsOf: $0) }
        await wake.moment()
        try await live.dav.delete(root)
        #expect(refusal == nil && fromFiles == png)

        let image = try #require(fromFiles.flatMap(ContactPhotoTools.cgImage))
        var draft = TeamSettingsDraft(try live.team())
        draft.description = "Made by a test"
        draft.config = [.visible, .open, .request]
        draft.enforcesPassword = true
        draft.usesOnePassword = true
        draft.password = UUID().uuidString
        draft.picture = .set(
            try #require(ContactPhotoTools.croppedJPEG(image, rect: CGRect(x: 0, y: 0, width: 200, height: 200))))
        for command in draft.commands(for: try live.team()) {
            let failure = await send(live, command)
            #expect(failure == nil, "\(failure ?? "")")
        }
        let team = try live.team()
        #expect(team.config.isSuperset(of: [.visible, .open, .request]))
        #expect(team.enforcesPassword && team.usesOnePassword && team.hasPassword)
        #expect(team.description == "Made by a test")
        #expect(team.webURL(server: live.server)?.absoluteString.contains(live.id) == true)
        let record = try #require(
            try await live.teams.store.teams(loginId: loginId).first { $0.remoteId == live.id }
        )
        #expect(!record.rawJSON.contains("password_single\""))

        let row = try await live.teams.store.serverResult(
            kind: ServerResultKind.teamPicture.rawValue, key: live.id, loginId: loginId)
        #expect(row?.answer(as: TeamPicture.self)?.data.isEmpty == false)

        // Too short a name is refused by the server too.
        #expect(await send(live, .create(name: "ab")) == "Circle name is too short")
        #expect(await send(live, .create(name: "ws67-live local", isLocal: true)) != nil)
    }

    /// The second user sees the team, asks, takes it back, asks again and is let in.
    private func joining(_ live: Live, window: NSWindow) async throws {
        let second = try await Other(
            live.server, try #require(environment["NCMAIL_LIVE_SECOND_USER"]),
            try #require(environment["NCMAIL_LIVE_SECOND_PASSWORD"]))
        await wake.moment()
        _ = try await second.row(.teams, ServerResultKind.teamsKey)
        #expect(try await second.team(live.id)?.standing == .outside)
        #expect(try await second.team(live.id)?.canJoin == true)
        #expect(await run(second, .join(teamId: live.id)).isSuccess)
        #expect(try await second.team(live.id)?.standing == .requesting)
        #expect(await run(second, .leave(teamId: live.id)).isSuccess)
        #expect(try await second.team(live.id)?.standing == .outside)
        #expect(await run(second, .join(teamId: live.id)).isSuccess)

        await wake.moment()
        live.teams.refresh(force: true)
        #expect(
            await awake(
                { live.teams.team(live.id)?.members.contains(where: \.isRequesting) == true }, limit: .seconds(20)))
        try await save(window, "request")
        let member = try #require(try live.team().members.first(where: \.isRequesting))
        #expect(try live.team().canAccept(member))
        #expect(await send(live, .acceptMember(teamId: live.id, memberId: member.memberId)) == nil)
        #expect(try live.team().memberCount == 2)
        #expect(await run(second, .setDescription(teamId: live.id, description: "x")).isSuccess == false)

        await wake.moment()
        let groups = try #require(
            try await second.row(.userGroups, ServerResultKind.teamsKey)?.answer(as: [UserGroup].self))
        if let group = groups.first {
            let members = try await second.row(.groupMembers, group.id)?.answer(as: [String].self)
            #expect(members?.count == group.count)
        }
    }

    /// Several at once, one of whom does not exist.
    private func adding(_ live: Live) async throws {
        let third = try #require(environment["NCMAIL_LIVE_THIRD_USER"])
        var found: [TeamCandidate]?
        await wake.moment()
        let search = Task { @MainActor in
            await live.teams.follow(.teamCandidates, key: third) { found = $0?.answer(as: [TeamCandidate].self) }
        }
        #expect(await awake({ found != nil }, limit: .seconds(20)))
        search.cancel()
        let user = try #require(TeamCandidates.offered(found ?? [], for: try live.team()).first { $0.id == third })
        let nobody = TeamCandidate(id: "ws67-live-nobody", type: .user, name: "Nobody")
        let address = TeamCandidate(id: "WS67-Live@example.net", type: .mail, name: "Address")
        #expect(await send(live, .addMembers(teamId: live.id, [user, nobody, address])) == nil)
        let team = try live.team()
        #expect(TeamCandidates.missing([user, nobody, address], in: team) == [nobody])
        #expect(TeamCandidates.offered(found ?? [], for: team).contains(user) == false)
        #expect(team.memberCount == 4)
    }

    private func making(_ live: Live, window: NSWindow) async throws {
        let folder = "ws67-live-plans"
        #expect(await send(live, .make(.folder(name: folder), teamId: live.id)) == nil)
        let again = await send(live, .make(.folder(name: folder), teamId: live.id))
        #expect(again?.contains(folder) == true)
        // A team that is not there: the folder must not stay behind.
        #expect(await send(live, .make(.folder(name: "ws67-live-orphan"), teamId: "ws67-nobody")) != nil)
        let orphan = live.dav.davRoot.appending(path: "files/\(live.name)/ws67-live-orphan/")
        await wake.moment()
        await #expect(throws: DAVError.self) {
            _ = try await live.dav.propfind(orphan, depth: .zero, properties: [.resourcetype])
        }

        let collective = TeamCommand.make(
            .collective(teamName: try live.team().collectiveName), teamId: live.id)
        let refused = await send(live, collective)
        #expect(refused == nil, "\(refused ?? "")")
        #expect(await send(live, .delete(teamId: live.id)) != nil, "the collective is in the way")

        let loginId = try #require(live.teams.loginId)
        if live.session.calendar.features.has(.talkRoomCreation, loginId: loginId) { try await talking(live) }
        let maker = TeamCalendars(
            center: live.session.calendar.management, store: live.teams.store, patience: .seconds(1_800))
        await wake.moment()
        let failure = await maker.make(live.title, for: live.id, sessionId: live.teams.sessionId, loginId: loginId)
        #expect(failure == nil, "\(failure ?? "")")
        let calendars = TeamCalendars.shared(
            with: live.id, among: try await live.teams.store.calendars(loginId: loginId))
        #expect(calendars.map(\.displayName) == [live.title])
        await wake.moment()
        let refusedCalendar = await maker.make(
            "ws67-live orphan", for: "ws67-nobody", sessionId: live.teams.sessionId, loginId: loginId)
        #expect(refusedCalendar != nil)
        #expect(
            try await live.teams.store.calendars(loginId: loginId).contains { $0.displayName == "ws67-live orphan" }
                == false)

        let row = try await live.teams.store.serverResult(
            kind: ServerResultKind.teamResources.rawValue, key: live.id, loginId: loginId)
        let items = try #require(row?.answer(as: [TeamResourceItem].self))
        #expect(items.contains { $0.provider == "files" && $0.name == folder })
        #expect(items.contains { $0.provider == "collectives" })
        // No other team came into being for the collective.
        #expect(live.teams.teams.filter { $0.name.hasPrefix("ws67-live") }.count == 1)
        try await save(window, "team")

        // The member it was shared with has the calendar.
        let second = try #require(environment["NCMAIL_LIVE_SECOND_USER"])
        let theirs = DAVClient(
            server: live.server,
            credentials: BasicCredentials(
                loginName: second, appPassword: try #require(environment["NCMAIL_LIVE_SECOND_PASSWORD"])))
        await wake.moment()
        let home = live.server.appending(path: "remote.php/dav/calendars/\(second)", directoryHint: .isDirectory)
        #expect(try await theirs.calendarHome(home).calendars.contains { $0.displayName?.contains(live.title) == true })
    }

    /// A conversation the whole team is in. The second user has to see it, and one for a team that is not
    /// there must not stay behind.
    private func talking(_ live: Live) async throws {
        let failure = await send(live, .make(.conversation(name: Self.conversation), teamId: live.id))
        #expect(failure == nil, "\(failure ?? "")")
        #expect(
            await send(live, .make(.conversation(name: "ws67-live orphan"), teamId: "ws67-nobody")) != nil)
        #expect(
            try await rooms(live.client).filter { $0.name.hasPrefix("ws67-live") }.map(\.name) == [Self.conversation])
        let second = try await Other(
            live.server, try #require(environment["NCMAIL_LIVE_SECOND_USER"]),
            try #require(environment["NCMAIL_LIVE_SECOND_PASSWORD"]))
        #expect(try await rooms(second.client).contains { $0.name == Self.conversation })
        let row = try await live.teams.store.serverResult(
            kind: ServerResultKind.teamResources.rawValue, key: live.id, loginId: try #require(live.teams.loginId))
        let items = row?.answer(as: [TeamResourceItem].self) ?? []
        #expect(items.contains { $0.provider == "talk" && $0.name == Self.conversation })
    }

    private static let conversation = "ws67-live talk"

    private func rooms(_ client: MailClient) async throws -> [(name: String, token: String)] {
        await wake.moment()
        let answer = try await client.get(
            Endpoint<OCSResponse<AnyJSON>>(
                name: "live.rooms", method: .get, base: .server, encodedPath: "ocs/v2.php/apps/spreed/api/v4/room",
                isRetryable: true)
        ).data
        guard case .array(let rooms) = answer else { return [] }
        return rooms.compactMap(\.objectValue).compactMap { room in
            room["displayName"]?.stringValue.flatMap { name in room["token"]?.stringValue.map { (name, $0) } }
        }
    }

    /// With the app the answer is ready. Without it, as on the development server, nothing shows and the
    /// snapshot remembers it.
    private func groupsAndRelated(_ live: Live) async throws {
        let second = try #require(environment["NCMAIL_LIVE_SECOND_USER"])
        let loginId = try #require(live.teams.loginId)
        await wake.moment()
        await live.session.engine.serverResults(sessionId: live.teams.sessionId)?
            .request(kind: .relatedItems, key: second)
        #expect(
            await awake(
                {
                    try await live.teams.store.serverResult(
                        kind: ServerResultKind.relatedItems.rawValue, key: second, loginId: loginId) != nil
                }, limit: .seconds(20)))
        let row = try await live.teams.store.serverResult(
            kind: ServerResultKind.relatedItems.rawValue, key: second, loginId: loginId)
        if row?.answer(as: RelatedItems.self) == nil {
            #expect(row?.payloadJSON.contains("empty") == true)
            #expect(await awake { !live.session.calendar.features.has(.relatedItems, loginId: loginId) })
        }
        #expect(await awake({ !live.teams.groups.isEmpty }, limit: .seconds(20)), "admin is in a group")
    }

    private func cleanUp(_ live: Live, store: MailStore) async {
        guard let loginId = live.teams.loginId else { return }
        for calendar in (try? await store.calendars(loginId: loginId)) ?? []
        where calendar.displayName?.hasPrefix("ws67-live") == true {
            await wake.moment()
            try? await live.dav.delete(live.dav.resolve(href: calendar.url), permanently: true)
        }
        for room in (try? await rooms(live.client)) ?? [] where room.name.hasPrefix("ws67-live") {
            await wake.moment()
            _ = try? await live.client.delete(.deleteTalkRoom(token: room.token))
        }
        for folder in ["ws67-live-plans", "ws67-live-orphan"] {
            await wake.moment()
            try? await live.dav.delete(live.dav.davRoot.appending(path: "files/\(live.name)/\(folder)/"))
        }
        // A team with a collective cannot be deleted before that is.
        let resources = try? await store.serverResult(
            kind: ServerResultKind.teamResources.rawValue, key: live.id, loginId: loginId)
        for item in resources?.answer(as: [TeamResourceItem].self) ?? [] where item.provider == "collectives" {
            for path in ["collectives/\(item.itemId)", "collectives/trash/\(item.itemId)"] {
                await wake.moment()
                _ = try? await live.client.delete(
                    Endpoint<EmptyResponse>(
                        name: "live.collective", method: .delete, base: .server,
                        encodedPath: "ocs/v2.php/apps/collectives/api/v1.0/\(path)", isRetryable: false))
            }
        }
        _ = await send(live, .delete(teamId: live.id))
    }
}
