// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailNet
import NCMailStore
import NCMailSync
import OSLog
import Observation

/// One login's Teams, live from the mirror: the `teams` row decides whether anything shows
/// (``TeamsGate``), `team` / `teamMember` hold what does. Shared by the sidebar rows and the
/// team view through ``TeamsModels``, so the gate is asked once per login.
///
/// The one network-adjacent call is `ServerResultFetcher.request` (registers interest,
/// answers nothing) and `run(_:)` for an edit, whose awaited value is an outcome; the data
/// always comes back through the table (ADR-0067, ADR-0097).
@MainActor
@Observable
final class TeamsModel {
    let sessionId: String
    private(set) var isAvailable = false
    private(set) var teams: [TeamSummary] = []
    /// The groups an administrator put the login in, by name.
    private(set) var groups: [UserGroup] = []
    private(set) var loginId: Int64?

    let store: MailStore
    private let fetcher: @MainActor () -> ServerResultFetcher?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(sessionId: String, store: MailStore, fetcher: @escaping @MainActor () -> ServerResultFetcher?) {
        self.sessionId = sessionId
        self.store = store
        self.fetcher = fetcher
    }

    func team(_ remoteId: String) -> TeamSummary? { teams.first { $0.remoteId == remoteId } }

    /// Follows the login for as long as the app runs. The model outlives an account that is removed and added
    /// again, which then has another row.
    func start() {
        guard task == nil else { return }
        task = Task { [weak self, store, sessionId] in
            var following: Task<Void, Never>?
            defer { following?.cancel() }
            do {
                for try await logins in store.observeLogins() {
                    let id = logins.first {
                        AccountSession.identifier(server: $0.serverURL, loginName: $0.loginName) == sessionId
                    }?.id
                    guard let self, id != loginId else { continue }
                    following?.cancel()
                    loginId = id
                    isAvailable = false
                    teams = []
                    groups = []
                    following = id.map { id in Task { [weak self] in await self?.follow(loginId: id) } }
                }
            } catch {
                Self.logger.error("login observation ended: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    private func follow(loginId: Int64) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.requestWhenEngineRuns() }
            group.addTask { await self.observe(loginId: loginId) }
            group.addTask { await self.observeGroups(loginId: loginId) }
        }
    }

    func group(_ id: String) -> UserGroup? { groups.first { $0.id == id } }

    /// Asks for a fresh list (subject to the five-minute expiry unless forced).
    func refresh(force: Bool = false) {
        guard let fetcher = fetcher() else { return }
        Task { await Self.request(fetcher, force: force) }
    }

    private static func request(_ fetcher: ServerResultFetcher, force: Bool = false) async {
        await fetcher.request(kind: .teams, key: ServerResultKind.teamsKey, force: force)
        await fetcher.request(kind: .userGroups, key: ServerResultKind.teamsKey, force: force)
    }

    /// Asks for one row and hands on whatever it holds, for as long as the calling task lives. Nil is no
    /// row yet.
    func follow(
        _ kind: ServerResultKind, key: String, _ apply: @MainActor (ServerResultRecord?) -> Void
    ) async {
        guard let loginId else { return }
        await fetcher()?.request(kind: kind, key: key)
        do {
            for try await row in store.observeServerResult(kind: kind.rawValue, key: key, loginId: loginId) {
                apply(row)
            }
        } catch {
            Self.logger.error("team row observation ended: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    /// The new team's id, or the sentence to show.
    func create(name: String, isLocal: Bool) async -> (id: String?, failure: String?) {
        let before = Set(teams.map(\.remoteId))
        if let failure = await perform(.create(name: name, isLocal: isLocal)) { return (nil, failure) }
        return (teams.first { !before.contains($0.remoteId) && $0.myLevel > 0 }?.remoteId, nil)
    }

    /// Runs one edit; nil when it worked, else the sentence to show.
    func perform(_ command: TeamCommand) async -> String? {
        guard let fetcher = fetcher() else {
            return String(localized: "Teams cannot be changed while this account is signed out.")
        }
        let outcome = await fetcher.run(command)
        guard case .failure(let error) = outcome else {
            // The rows are written; the observation may bring them a moment later.
            if isAvailable, let loginId { teams = await load(loginId: loginId) }
            return nil
        }
        Self.logger.info("team edit refused: \(error.description, privacy: .public)")
        return Self.sentence(for: error, after: command)
    }

    nonisolated static func sentence(for error: MailError, after command: TeamCommand) -> String {
        switch error {
        case .transport:
            return String(localized: "The server could not be reached. Try again when online.")
        case .forbidden:
            return String(localized: "The server does not let you do this. Your role in the team may have changed.")
        case .rateLimited:
            return String(localized: "The server allows only a few of these at a time. Try again in a minute.")
        case .server(405, _):
            if case .make(.folder(let name), _) = command {
                return String(localized: "There is already something called “\(name)” in your files.")
            }
        case .server(_, let message?):
            // An unexpected failure has the server's name for it on the first line.
            if let words = message.split(whereSeparator: \.isNewline).last { return String(words) }
        default:
            break
        }
        return String(localized: "The server refused the change.")
    }

    /// The login's engine can start after the sidebar is drawn; the cached rows show
    /// meanwhile, and the refresh goes out once the fetcher exists.
    private func requestWhenEngineRuns() async {
        for _ in 0..<60 {
            if let fetcher = fetcher() {
                await Self.request(fetcher)
                return
            }
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return }
        }
    }

    private func observe(loginId: Int64) async {
        do {
            // The row is written after `team` and `teamMember`, so each emission is a
            // consistent moment to read both.
            for try await row in store.observeServerResult(
                kind: ServerResultKind.teams.rawValue, key: ServerResultKind.teamsKey, loginId: loginId)
            {
                let available = TeamsGate.isAvailable(row)
                teams = available ? await load(loginId: loginId) : []
                isAvailable = available
            }
        } catch {
            Self.logger.error("teams observation ended: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    private func observeGroups(loginId: Int64) async {
        do {
            for try await row in store.observeServerResult(
                kind: ServerResultKind.userGroups.rawValue, key: ServerResultKind.teamsKey, loginId: loginId)
            {
                groups = (row?.answer(as: [UserGroup].self) ?? [])
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
        } catch {
            Self.logger.error("groups observation ended: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    private func load(loginId: Int64) async -> [TeamSummary] {
        do {
            var summaries: [TeamSummary] = []
            for record in try await store.teams(loginId: loginId) {
                guard let id = record.id else { continue }
                summaries.append(TeamSummary(record: record, members: try await store.teamMembers(teamId: id)))
            }
            return summaries.sorted(by: TeamSummary.precedes)
        } catch {
            Self.logger.error("teams read failed: \(String(describing: type(of: error)), privacy: .public)")
            return teams
        }
    }

    nonisolated static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "teams")
}

/// The ``TeamsModel`` of each login, created and started on first use from a view body —
/// the same lifetime as `ContactsBrowser`'s login models. A registry rather than a view's
/// `@State` because the sidebar rows must decide to draw nothing at all, and a view that
/// draws nothing never runs its `.task`.
@MainActor
enum TeamsModels {
    private static var models: [String: TeamsModel] = [:]

    static func model(_ sessionId: String, session: AppSession) -> TeamsModel {
        if let model = models[sessionId] { return model }
        let model = TeamsModel(sessionId: sessionId, store: session.store) { [weak session] in
            session?.engine.serverResults(sessionId: sessionId)
        }
        models[sessionId] = model
        model.start()
        return model
    }
}
