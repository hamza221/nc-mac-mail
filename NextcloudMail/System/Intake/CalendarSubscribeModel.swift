// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import NCMailSync
import NextcloudUI
import OSLog
import Observation

/// Offers a `webcal:` link as a subscription. Nothing is written before ``subscribe()``.
@MainActor
@Observable
final class CalendarSubscribeModel {
    enum Phase: Equatable {
        case asking, working, failed, done
    }

    let url: URL
    var name: String
    private(set) var phase = Phase.asking

    /// What each login is subscribed to, by ``CalendarLogin/id``.
    private var known: [CalendarLogin.ID: Set<String>] = [:]
    @ObservationIgnored private let shell: CalendarShell
    @ObservationIgnored private let store: MailStore
    private var chosenLogin: CalendarLogin.ID?

    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")

    init(_ url: URL, shell: CalendarShell, store: MailStore) {
        self.url = url
        self.shell = shell
        self.store = store
        // The web client names it after the host as well.
        name = url.host(percentEncoded: false) ?? ""
    }

    /// What the user is about to trust, with the host as it is and not as it may pretend to be.
    var address: String { url.absoluteString }

    /// Those that have calendars: the writer needs one of theirs to find the home.
    var logins: [CalendarLogin] { shell.catalog.logins.filter { !$0.calendars.isEmpty } }

    var loginId: CalendarLogin.ID? {
        get { logins.contains { $0.id == chosenLogin } ? chosenLogin : logins.first?.id }
        set { chosenLogin = newValue }
    }

    func title(of login: CalendarLogin) -> String { "\(login.loginName) · \(login.host)" }

    /// Whether the chosen login has it. `webcal://a/b`, `webcals://a/b` and `https://a/b` are one.
    var isKnown: Bool { loginId.flatMap { known[$0] }?.contains(Self.key(url.absoluteString)) ?? false }

    /// Also called when the calendar list changes.
    func calendarsChanged() async {
        for login in logins {
            guard let row = login.calendars.first?.loginId else { continue }
            let calendars = (try? await store.calendars(loginId: row)) ?? []
            known[login.id] = Set(calendars.compactMap(\.sourceURL).map(Self.key))
        }
    }

    var canSubscribe: Bool {
        loginId != nil && !isKnown && !name.allSatisfy(\.isWhitespace) && (phase == .asking || phase == .failed)
    }

    func subscribe() async {
        guard canSubscribe, let login = logins.first(where: { $0.id == loginId }),
            let row = login.calendars.first?.loginId
        else { return }
        phase = .working
        do {
            guard let writer = shell.writer(login.id) else { throw CalendarWriteError.noSuchCalendar }
            // The link as it is: the server reads `webcal:` and `webcals:`, and the web client
            // sends them like that too. The colour is the web's for the same link.
            try await writer.subscribe(
                to: url,
                CalendarChange(
                    name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                    color: WidgetSnapshot.Event.hex(NCUsernameColor.rgb(for: url.absoluteString))),
                loginId: row)
            phase = .done
        } catch {
            Self.logger.error("subscribing failed: \(String(describing: error), privacy: .private)")
            phase = .failed
        }
    }

    private static func key(_ address: String) -> String {
        address.replacing(/^[A-Za-z]+:/, with: "")
    }
}
