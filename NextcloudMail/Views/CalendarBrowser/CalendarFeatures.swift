// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import OSLog
import Observation

/// What each login's server offers, live, for a control that is hidden without it
/// ([ADR-0151](../../../docs/decisions/0151-server-features-come-from-the-version-and-the-app-list.md)).
@MainActor
@Observable
final class CalendarFeatures {
    private var snapshots: [Int64: ServerSnapshot] = [:]
    @ObservationIgnored private var observation: Task<Void, Never>?

    init(store: MailStore) {
        observation = Task { [weak self] in
            do {
                for try await rows in store.observeServerSnapshots() {
                    guard let self else { return }
                    let new = Dictionary(rows.compactMap { row in row.snapshot.map { (row.loginId, $0) } }) {
                        first, _ in first
                    }
                    if new != snapshots { snapshots = new }
                }
            } catch {
                Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")
                    .error("feature observation stopped: \(String(describing: error), privacy: .public)")
            }
        }
    }

    deinit { observation?.cancel() }

    func has(_ feature: ServerFeature, loginId: Int64) -> Bool { feature.isAvailable(on: snapshots[loginId]) }
}

/// The pages of the server's other apps that a task or card opens in the browser.
nonisolated enum CalendarWebLinks {
    /// The Tasks app's page of one task: the web's `generateTaskUrl`.
    ///
    /// - Parameter href: the object's path; its last two parts name the calendar and the task.
    static func task(_ href: String, on server: URL) -> URL? {
        // Split before decoding: a name may hold an escaped slash.
        let parts = href.split(separator: "/").compactMap { $0.removingPercentEncoding }
        guard parts.count >= 2 else { return nil }
        let names = parts.suffix(2).compactMap { $0.addingPercentEncoding(withAllowedCharacters: .unreserved) }
        guard names.count == 2 else { return nil }
        return page("tasks/calendars/\(names[0])/tasks/\(names[1])", on: server)
    }

    /// A card is `card-12.ics` in its board's calendar.
    static func deckCard(_ href: String, on server: URL) -> URL? {
        guard let match = href.firstMatch(of: /\/card-(\d+)\.ics$/) else { return nil }
        return page("deck/card/\(match.1)", on: server)
    }

    static func deckBoard(_ href: String, on server: URL) -> URL? {
        guard let match = href.firstMatch(of: /app-generated--deck--board-(\d+)/) else { return nil }
        return page("deck/board/\(match.1)", on: server)
    }

    /// The page where others book an appointment.
    static func appointment(_ token: String, on server: URL) -> URL? {
        token.addingPercentEncoding(withAllowedCharacters: .unreserved).flatMap {
            page("calendar/appointment/\($0)", on: server)
        }
    }

    /// With `index.php`, which works on every server; the pretty addresses need a rewrite rule.
    private static func page(_ path: String, on server: URL) -> URL? {
        let base = server.absoluteString
        return URL(string: base + (base.hasSuffix("/") ? "" : "/") + "index.php/apps/" + path)
    }
}

extension CharacterSet {
    /// What `encodeURIComponent` leaves alone, as far as names have it.
    fileprivate nonisolated static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}
