// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Observation

/// Finds people to invite: the mirror while typing, then the server's users as their rows arrive.
@MainActor
@Observable
final class AttendeeFinder {
    private(set) var suggestions: [AttendeeSuggestion] = []

    @ObservationIgnored private let services: EventEditorServices
    /// Knows the login's contacts and mail. Made again when the event goes to another login.
    @ObservationIgnored private var local: (loginId: Int64, provider: RecipientSuggestionProvider)?

    /// One letter is most of a large server.
    static let minimumServerTerm = 2

    init(services: EventEditorServices) { self.services = services }

    func clear() { suggestions = [] }

    /// Suggests until the task is cancelled.
    ///
    /// - Parameters:
    ///   - invited: who is on the event already, lowercased.
    ///   - pause: how long somebody has to stop typing first.
    func find(
        _ term: String, in group: EventCalendarGroup, invited: Set<String>, pause: Duration = .milliseconds(150)
    ) async {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return clear() }
        do { try await Task.sleep(for: pause) } catch { return }
        let store = services.store
        let found = await provider(group.loginId).localSuggestions(matching: term)
        // Teams are mirrored for the contacts. Asking keeps them from being a day old.
        var teams: [TeamRecord] = []
        if group.features.contains(.teams) {
            await services.results(group.sessionId)?.request(kind: .teams, key: ServerResultKind.teamsKey)
            teams = (try? await store.teams(loginId: group.loginId)) ?? []
        }
        guard !Task.isCancelled else { return }
        func show(_ users: [FoundPrincipal]) {
            let new = AttendeeSuggestions.merge(
                term: term, local: found, teams: teams, users: users, invited: invited)
            if new != suggestions { suggestions = new }
        }
        show([])
        let key = SchedulingKey.search(term)
        guard key.count >= Self.minimumServerTerm else { return }
        await services.scheduling(group.sessionId)?.requestPrincipals(matching: key)
        do {
            for try await row in store.observeServerResult(
                kind: SchedulingKind.principalSearch.rawValue, key: key, loginId: group.loginId)
            {
                guard let row else { continue }
                if group.features.contains(.teams) {
                    teams = (try? await store.teams(loginId: group.loginId)) ?? teams
                }
                guard !Task.isCancelled else { return }
                show(SchedulingAnswer<[FoundPrincipal]>(row).value ?? [])
            }
        } catch {
            EventEditorModel.logger.error(
                "the search for people stopped: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    private func provider(_ loginId: Int64) -> RecipientSuggestionProvider {
        if let local, local.loginId == loginId { return local.provider }
        // Without a fetcher: mail's own search on the server knows the same contacts again.
        let provider = RecipientSuggestionProvider(store: services.store, loginId: loginId, fetcher: nil)
        local = (loginId, provider)
        return provider
    }

    /// The members of a team, once the server has answered. Nil: it could not be asked, or has nobody to
    /// invite.
    func members(ofTeam teamId: String, in group: EventCalendarGroup) async -> [TeamGuest]? {
        let kind = SchedulingKind.teamGuests.rawValue
        if let scheduling = services.scheduling(group.sessionId), !services.isOffline() {
            await scheduling.askGuests(ofTeam: teamId)
        }
        // Offline an answer from before will do.
        let row = try? await services.store.serverResult(kind: kind, key: teamId, loginId: group.loginId)
        return row.flatMap { SchedulingAnswer<[TeamGuest]>($0).value }
    }
}
