// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import OSLog
import Observation

/// What the Calendar page shows for each signed-in login, observed from the mirror, and what it
/// changes there. Every change is a queued row; the only answer it waits for is whether the server
/// check got one.
@MainActor
@Observable
final class CalendarLoginsModel {
    /// One login. Without the row's bookkeeping, which changes on every sync.
    nonisolated struct Login: Identifiable, Equatable, Sendable {
        /// `AccountSession.id`.
        let id: String
        let name: String
        let server: URL
        /// Nil until the first sign-in has written the row.
        var loginId: Int64?
        /// The calendars the server would send invitations to.
        var choices: [CalendarInfo] = []
        var defaultCalendar: Int64?
        var hasBirthdays = false
        /// The user's name in the server's addresses, percent-encoded. It is not always the login name.
        var userPart: String?
        var snapshot: ServerSnapshot?

        /// `principals/users/…`, as the web client shows it for iOS and macOS.
        var principalAddress: URL? {
            userPart.flatMap { URL(string: Self.path("remote.php/dav/principals/users/\($0)/", on: server)) }
        }
        var davAddress: URL? { URL(string: Self.path("remote.php/dav", on: server)) }
        var availabilityPage: URL? { URL(string: Self.path("index.php/settings/user/availability", on: server)) }

        /// As text: `userPart` is encoded already.
        private static func path(_ path: String, on server: URL) -> String {
            let base = server.absoluteString
            return base + (base.hasSuffix("/") ? "" : "/") + path
        }
    }

    enum Check: Equatable {
        case running
        /// No answer. What was known before still is.
        case failed
    }

    private(set) var logins: [Login] = []
    private(set) var checks: [Login.ID: Check] = [:]
    var failure: String?

    private let store: MailStore
    private let writer: @MainActor (_ sessionId: String) -> CalendarWriter?
    private let checkServer: @MainActor (_ sessionId: String) async -> Bool
    @ObservationIgnored private var watches: [Login.ID: Task<Void, Never>] = [:]
    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")

    /// - Parameters:
    ///   - writer: the login's queue. Nil while it is not running, and then its rows wait for it.
    ///   - check: `ServerFeatureCheck.check()`: whether there was an answer.
    init(
        store: MailStore, writer: @escaping @MainActor (_ sessionId: String) -> CalendarWriter?,
        check: @escaping @MainActor (_ sessionId: String) async -> Bool
    ) {
        self.store = store
        self.writer = writer
        checkServer = check
    }

    // MARK: - Observation

    func watch(_ sessions: [(id: String, identity: ServerIdentity)]) {
        for id in watches.keys where !sessions.contains(where: { $0.id == id }) {
            watches.removeValue(forKey: id)?.cancel()
        }
        let known = Dictionary(logins.map { ($0.id, $0) }) { first, _ in first }
        logins = sessions.compactMap { session in
            known[session.id]
                ?? URL(string: session.identity.serverURL).map {
                    Login(id: session.id, name: session.identity.loginName, server: $0)
                }
        }
        for session in sessions where watches[session.id] == nil {
            watches[session.id] = observe(session.identity, id: session.id)
        }
    }

    func stop() {
        for watch in watches.values { watch.cancel() }
        watches = [:]
    }

    private func observe(_ identity: ServerIdentity, id: Login.ID) -> Task<Void, Never> {
        Task { [weak self, store] in
            do {
                for try await row in store.observeLogin(for: identity) {
                    guard let loginId = row?.id else { continue }
                    self?.update(id) { $0.loginId = loginId }
                    // The row keeps its id, so the first one is enough.
                    await withTaskGroup(of: Void.self) { group in
                        group.addTask { await self?.observeCalendars(loginId, id) }
                        group.addTask { await self?.observeSnapshot(loginId, id) }
                    }
                    return
                }
            } catch {
                Self.logger.error("login observation stopped: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private func observeCalendars(_ loginId: Int64, _ id: Login.ID) async {
        do {
            for try await rows in store.observeCalendars(loginId: loginId) {
                update(id) { login in
                    login.choices = rows.filter(\.canBeDefault).compactMap(CalendarInfo.init)
                    login.defaultCalendar = rows.first(where: \.isDefaultSchedule)?.id
                    login.hasBirthdays = rows.contains(where: \.isBirthdays)
                    login.userPart = rows.lazy.filter { $0.delegatorURL == nil }.compactMap(Self.userPart).first
                }
            }
        } catch {
            Self.logger.error("calendar observation stopped: \(String(describing: error), privacy: .public)")
        }
    }

    private func observeSnapshot(_ loginId: Int64, _ id: Login.ID) async {
        do {
            for try await row in store.observeServerSnapshot(loginId: loginId) {
                update(id) { $0.snapshot = row?.snapshot }
            }
        } catch {
            Self.logger.error("snapshot observation stopped: \(String(describing: error), privacy: .public)")
        }
    }

    private func update(_ id: Login.ID, _ change: (inout Login) -> Void) {
        guard let index = logins.firstIndex(where: { $0.id == id }) else { return }
        var login = logins[index]
        change(&login)
        if logins[index] != login { logins[index] = login }
    }

    /// `alice` of `…/calendars/alice/personal/`.
    private static func userPart(of calendar: CalendarRecord) -> String? {
        guard let home = calendar.url.range(of: "/calendars/") else { return nil }
        return calendar.url[home.upperBound...].split(separator: "/").first.map(String.init)
    }

    // MARK: - Changes

    func setDefaultCalendar(_ calendarId: Int64, of login: Login) async {
        await write(login) { try await $0.setDefaultCalendar(calendarId) }
    }

    func setBirthdays(_ isOn: Bool, of login: Login) async {
        guard let loginId = login.loginId else { return }
        await write(login) { try await $0.setBirthdayCalendar(isOn, loginId: loginId) }
    }

    func check(_ login: Login) async {
        guard checks[login.id] != .running else { return }
        checks[login.id] = .running
        checks[login.id] = await checkServer(login.id) ? nil : .failed
    }

    private func write(_ login: Login, _ change: (CalendarWriter) async throws -> Void) async {
        failure = nil
        do {
            try await change(writer(login.id) ?? MutationQueue(store: store).calendar)
        } catch {
            Self.logger.error("a calendar choice was not queued: \(String(describing: error), privacy: .public)")
            failure = String(localized: "This could not be changed.")
        }
    }
}
