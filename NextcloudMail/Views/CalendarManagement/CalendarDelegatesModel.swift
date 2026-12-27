// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Observation

/// Who may act for a login. WS-59 can put its view into Settings as it is.
@MainActor
@Observable
final class CalendarDelegatesModel {
    let login: CalendarLogin
    let search: CalendarPeopleSearch
    /// Nil until there was an answer.
    private(set) var delegates: [CalendarDelegate]?
    private(set) var busy: Set<URL> = []
    private(set) var isAsking = false
    private(set) var failure: String?
    /// Who is about to lose their access.
    var revoking: CalendarDelegate?

    @ObservationIgnored private let center: CalendarManagementCenter

    init(login: CalendarLogin, center: CalendarManagementCenter) {
        self.login = login
        self.center = center
        search = CalendarPeopleSearch(sessionId: login.id, loginId: login.rowId ?? 0, center: center)
    }

    var isOffline: Bool { center.isOffline() }

    /// The login's own name is never among them.
    var found: [CalendarSharee] {
        let known = Set((delegates ?? []).map { $0.url.path() })
        return search.results(except: [], onlyUsers: true).filter { !known.contains($0.url?.path() ?? "") }
    }

    func observe() async {
        guard let store = center.shell?.store, let row = login.rowId else { return }
        async let asked: Void = refresh()
        do {
            for try await record in store.observeServerResult(
                kind: CalendarManagementRow.delegates, key: CalendarManagementRow.onlyKey, loginId: row)
            {
                if let answer = record?.answer(as: [CalendarDelegate].self) { delegates = answer }
            }
        } catch {
            CalendarManagementCenter.logger.error(
                "delegate observation stopped: \(String(describing: error), privacy: .public)")
        }
        await asked
    }

    func refresh() async {
        isAsking = true
        defer { isAsking = false }
        settle(await center.run(.readDelegates, sessionId: login.id))
    }

    func add(_ person: CalendarSharee, _ access: DelegateAccess) async {
        guard let url = person.url else { return }
        if await run(.delegate(to: url, access), url) { search.clear() }
    }

    func setAccess(_ delegate: CalendarDelegate, _ access: DelegateAccess) async {
        guard access != delegate.access else { return }
        await run(.delegate(to: delegate.url, access), delegate.url)
    }

    func confirmRevoking() async {
        guard let url = revoking?.url else { return }
        revoking = nil
        await run(.revokeDelegate(url), url)
    }

    @discardableResult
    private func run(_ command: CalendarManagementCommand, _ url: URL) async -> Bool {
        guard busy.insert(url).inserted else { return false }
        defer { busy.remove(url) }
        return settle(await center.run(command, sessionId: login.id))
    }

    @discardableResult
    private func settle(_ outcome: CommandOutcome) -> Bool {
        guard case .failure(let error) = outcome else {
            failure = nil
            return true
        }
        failure = CalendarManagementText.failure(
            error, refused: String(localized: "Your server does not allow this."))
        return false
    }
}
