// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import OSLog
import Observation

/// The calendars of every signed-in login, live: what decides whether there is a calendar at all,
/// what the calendar list shows, and what gives an event its colour and its owner.
@MainActor
@Observable
final class CalendarCatalog {
    /// In the order they were signed in, which is the sidebar's.
    private(set) var logins: [CalendarLogin] = []
    /// False until every login's calendars were read once, so that nothing says "no calendars"
    /// while the answer is on its way.
    private(set) var isLoaded = false

    var hasCalendars: Bool { logins.contains { !$0.calendars.isEmpty } }

    /// Everything running for one login. Cancelled as one.
    private struct Watch {
        let task: Task<Void, Never>
        var isLoaded = false
    }

    private let store: MailStore
    @ObservationIgnored private var watches: [String: Watch] = [:]

    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")

    init(store: MailStore) {
        self.store = store
    }

    /// Follows the sessions: a new login's calendars are read, and a signed-out one's are gone at
    /// once, whether or not its local copy stays.
    func watch(_ sessions: [(id: String, identity: ServerIdentity)]) {
        for id in watches.keys where !sessions.contains(where: { $0.id == id }) {
            watches.removeValue(forKey: id)?.task.cancel()
        }
        let known = Dictionary(logins.map { ($0.id, $0) }) { first, _ in first }
        logins = sessions.map { session in
            known[session.id]
                ?? CalendarLogin(
                    id: session.id, loginName: session.identity.loginName,
                    host: URL(string: session.identity.serverURL)?.host() ?? session.identity.serverURL,
                    server: URL(string: session.identity.serverURL))
        }
        for session in sessions where watches[session.id] == nil {
            watches[session.id] = Watch(task: observe(session.identity, id: session.id))
        }
        updateLoaded()
    }

    // MARK: - Observation

    private func observe(_ identity: ServerIdentity, id: String) -> Task<Void, Never> {
        Task { [weak self, store] in
            do {
                // The row appears moments after a first sign-in, and then keeps its id.
                for try await login in store.observeLogin(for: identity) {
                    guard let self, let loginId = login?.id else { continue }
                    let addresses = observeAddresses(
                        MailStore.calendarOwnAddressesKey(loginId: loginId), as: Set<String>.self, id: id
                    ) { $0.addresses = $1 ?? [] }
                    let delegators = observeAddresses(
                        MailStore.calendarDelegatorAddressesKey(loginId: loginId), as: [String: Set<String>].self,
                        id: id
                    ) { $0.delegators = $1 ?? [:] }
                    defer {
                        addresses.cancel()
                        delegators.cancel()
                    }
                    for try await records in store.observeCalendars(loginId: loginId) {
                        calendarsChanged(records.compactMap(CalendarInfo.init), id: id, row: loginId)
                    }
                }
            } catch {
                Self.logger.error("calendar observation stopped: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private func calendarsChanged(_ calendars: [CalendarInfo], id: String, row: Int64) {
        guard let index = logins.firstIndex(where: { $0.id == id }) else { return }
        if logins[index].rowId != row { logins[index].rowId = row }
        if logins[index].calendars != calendars { logins[index].calendars = calendars }
        watches[id]?.isLoaded = true
        updateLoaded()
    }

    private func updateLoaded() {
        let loaded = !watches.isEmpty && watches.values.allSatisfy(\.isLoaded)
        if loaded != isLoaded { isLoaded = loaded }
    }

    /// The user's own addresses, or their delegators', as the calendar mirror read them from the
    /// principals.
    private func observeAddresses<Value: Decodable & Sendable>(
        _ key: String, as type: Value.Type, id: String,
        set: @escaping @MainActor (inout CalendarLogin, Value?) -> Void
    ) -> Task<Void, Never> {
        Task { [weak self, store] in
            do {
                for try await json in store.observeMetaValue(forKey: key) {
                    let found = json.flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
                    guard let self, let index = logins.firstIndex(where: { $0.id == id }) else { continue }
                    var login = logins[index]
                    set(&login, found)
                    if logins[index] != login { logins[index] = login }
                }
            } catch {
                Self.logger.error("address observation stopped: \(String(describing: error), privacy: .public)")
            }
        }
    }
}
