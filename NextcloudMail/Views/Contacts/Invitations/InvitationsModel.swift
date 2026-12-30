// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import OSLog
import Observation

/// One open invitation, as its row has it. The token is not in the row (ADR-0285), so it is not here.
nonisolated struct OpenInvitation: Identifiable, Hashable, Decodable, Sendable {
    let key: String
    let email: String?
    let name: String?
    let createdAt: TimeInterval
    let expiresAt: TimeInterval?

    var id: String { key }
    var title: String { name ?? email ?? String(localized: "Link only") }
    var created: Date { Date(timeIntervalSince1970: createdAt) }
    var expires: Date? { expiresAt.map(Date.init(timeIntervalSince1970:)) }
}

/// What the other server gets when an invitation is accepted.
nonisolated struct InvitationSender: Hashable, Sendable {
    let cloudId: String
    let name: String
    let email: String?

    private struct Row: Decodable {
        let id: String
        let name: String
        let email: String?
    }

    /// - Parameter server: the login's server. It sends its host without a port, so this does too.
    init?(_ payload: ServerResultPayload, server: String) {
        guard let row = payload.decoded(Row.self), let host = URL(string: server)?.host() else { return nil }
        cloudId = "\(row.id)@\(host)"
        name = row.name
        email = row.email
    }
}

extension ServerResultPayload {
    nonisolated fileprivate func decoded<Value: Decodable>(_ type: Value.Type) -> Value? {
        guard case .ready(let data) = self, let text = try? JSONEncoder().encode(data) else { return nil }
        return try? JSONDecoder().decode(type, from: text)
    }
}

/// Why a command did not work, as the sentence to show.
nonisolated struct InvitationRefusal: Error, Equatable {
    let text: String

    init(_ text: String) { self.text = text }

    init(_ error: MailError, accepting: Bool = false) {
        text =
            switch error {
            case .server(_, let message?) where !message.isEmpty: message
            case .transport: String(localized: "The server could not be reached. Try again when online.")
            case .rateLimited: String(localized: "Too many invitations in a short time. Try again in an hour.")
            case .unauthorized: String(localized: "Sign in to this account again to use invitations.")
            case .forbidden: String(localized: "The administrator has switched off external invitations.")
            case .notFound where !accepting:
                String(localized: "This invitation is no longer open. It was accepted or revoked, or it has expired.")
            default: String(localized: "The server refused the request.")
            }
    }
}

/// One login's invitations to people on other servers, live from the mirror
/// ([ADR-0157](../../../../docs/decisions/0157-external-invitations-are-online-commands.md)). Shared by
/// the sidebar row, the list and the detail through ``InvitationsModels``.
@MainActor
@Observable
final class InvitationsModel {
    enum Visibility {
        /// The server has not answered yet, now or in an earlier launch.
        case unknown
        /// It does not have them, or not switched on.
        case hidden
        case shown
    }

    /// An invitation accepted a moment ago.
    struct Accepted: Equatable {
        let server: String
        let contactUID: String?
    }

    let sessionId: String
    private(set) var invitations: [OpenInvitation] = []
    /// ``OpenInvitation/key`` of the one in the detail column.
    var selection: String?
    var accepted: Accepted?

    private var isOffered: Bool?
    private var payload: ServerResultPayload?

    private let store: MailStore
    private let fetcher: @MainActor () -> ServerResultFetcher?
    private let syncContacts: @MainActor () async -> Void
    @ObservationIgnored private var login: (id: Int64, server: String, name: String)?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(
        sessionId: String, store: MailStore, fetcher: @escaping @MainActor () -> ServerResultFetcher?,
        syncContacts: @escaping @MainActor () async -> Void
    ) {
        self.sessionId = sessionId
        self.store = store
        self.fetcher = fetcher
        self.syncContacts = syncContacts
    }

    var visibility: Visibility {
        guard let isOffered else { return .unknown }
        guard isOffered else { return .hidden }
        return payload.map { $0.isReady ? .shown : .hidden } ?? .unknown
    }

    var selected: OpenInvitation? { invitations.first { $0.key == selection } }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self, store, sessionId] in
            var following: Task<Void, Never>?
            defer { following?.cancel() }
            do {
                try await PeopleLogin.follow(store: store, sessionId: sessionId) { login in
                    following?.cancel()
                    self?.reset(to: login)
                    following = login?.id.map { id in Task { [weak self] in await self?.follow(loginId: id) } }
                }
            } catch {
                Self.logger.error("login observation ended: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    private func reset(to login: LoginRecord?) {
        // What the window already chose for this login stays when its row is first found.
        if self.login != nil {
            selection = nil
            accepted = nil
        }
        self.login = login.flatMap { login in login.id.map { ($0, login.serverURL, login.loginName) } }
        isOffered = nil
        payload = nil
        invitations = []
    }

    private func follow(loginId: Int64) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.observeServer(loginId: loginId) }
            group.addTask { await self.observeList(loginId: loginId) }
        }
    }

    /// Asks for a fresh list, unless the last one is younger than five minutes.
    func refresh() {
        guard isOffered == true, let fetcher = fetcher() else { return }
        Task { await fetcher.request(kind: .invitations, key: ServerResultKind.invitationsKey) }
    }

    // MARK: - Commands

    /// - Returns: the key of the new invitation, which is selected.
    func create(email: String, message: String) async throws(InvitationRefusal) {
        // The server would drop a message without an address, and says nothing about it.
        if case .created(let key) = try await run(.create(email: email, message: email.isEmpty ? "" : message)) {
            selection = key
        }
    }

    func send(_ invitation: OpenInvitation, to email: String, message: String) async throws(InvitationRefusal) {
        _ = try await run(.send(key: invitation.key, email: email, message: message))
    }

    func resend(_ invitation: OpenInvitation) async throws(InvitationRefusal) {
        _ = try await run(.resend(key: invitation.key))
    }

    func revoke(_ invitation: OpenInvitation) async throws(InvitationRefusal) {
        _ = try await run(.revoke(key: invitation.key))
        if selection == invitation.key { selection = nil }
    }

    /// Accepts, then syncs the contacts so that the new one arrives.
    func accept(_ invitation: InvitationReference) async throws(InvitationRefusal) {
        guard case .accepted(let uid) = try await run(.accept(invitation), accepting: true) else { return }
        await syncContacts()
        accepted = Accepted(server: invitation.server, contactUID: uid)
    }

    /// The link or the code, for the pasteboard. Do not keep it.
    func copy(_ form: InvitationForm, of invitation: OpenInvitation) async throws(InvitationRefusal) -> String {
        switch await (try running()).copy(form, of: invitation.key) {
        case .success(let text): return text
        case .failure(let error): throw InvitationRefusal(error)
        }
    }

    /// What accepting would send, read from the server now. Nil when it did not answer.
    func sender() async -> InvitationSender? {
        guard let login, let fetcher = fetcher() else { return nil }
        await fetcher.refreshOwnDetails()
        let row = try? await store.serverResult(
            kind: ServerResultKind.ownDetails.rawValue, key: ServerResultKind.ownDetailsKey, loginId: login.id)
        return row.flatMap { try? ServerResultPayload(payloadJSON: $0.payloadJSON) }
            .flatMap { InvitationSender($0, server: login.server) }
    }

    /// The name on an invitation's email: the one of the account, or what the user signs in with when the
    /// server does not answer. Nil once signed out.
    func senderName() async -> String? {
        guard let login else { return nil }
        return await sender()?.name ?? login.name
    }

    private func running() throws(InvitationRefusal) -> ServerResultFetcher {
        guard let fetcher = fetcher() else {
            throw InvitationRefusal(String(localized: "Sign in to this account to use invitations."))
        }
        return fetcher
    }

    private func run(
        _ command: InvitationCommand, accepting: Bool = false
    ) async throws(InvitationRefusal) -> InvitationAnswer {
        switch await (try running()).run(command) {
        case .success(let answer): return answer
        case .failure(let error): throw InvitationRefusal(error, accepting: accepting)
        }
    }

    // MARK: - The mirror

    /// The check at each launch writes this row, so the list is asked for once it is known that there
    /// is one, and by then the login's engines run.
    private func observeServer(loginId: Int64) async {
        do {
            for try await row in store.observeServerSnapshot(loginId: loginId) {
                isOffered = row.map { ServerFeature.externalInvitations.isAvailable(on: $0.snapshot) }
                refresh()
            }
        } catch {
            Self.logger.error(
                "server check observation ended: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    private func observeList(loginId: Int64) async {
        do {
            for try await row in store.observeServerResult(
                kind: ServerResultKind.invitations.rawValue, key: ServerResultKind.invitationsKey, loginId: loginId)
            {
                let payload = row.flatMap { try? ServerResultPayload(payloadJSON: $0.payloadJSON) }
                // A list from days ago can hold some that have expired since.
                invitations = (payload?.decoded([OpenInvitation].self) ?? []).filter { ($0.expires ?? .now) >= .now }
                self.payload = payload
            }
        } catch {
            Self.logger.error("invitations observation ended: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    nonisolated private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "invitations")
}

/// The ``InvitationsModel`` of each login, for the reason ``TeamsModels`` exists: the sidebar row has
/// to decide to draw nothing, and a view that draws nothing never runs its `.task`.
@MainActor
enum InvitationsModels {
    private static var models: [String: InvitationsModel] = [:]

    static func model(_ sessionId: String, session: AppSession) -> InvitationsModel {
        if let model = models[sessionId] { return model }
        let model = InvitationsModel(
            sessionId: sessionId, store: session.store,
            fetcher: { [weak session] in session?.engine.serverResults(sessionId: sessionId) },
            syncContacts: { [weak session] in _ = await session?.engine.contacts(sessionId: sessionId)?.syncNow() })
        models[sessionId] = model
        model.start()
        return model
    }
}
