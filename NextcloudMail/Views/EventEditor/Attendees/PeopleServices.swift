// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import NCMailSync

/// What finding people and their free times needs of the app, for whatever people are added to.
@MainActor
protocol PeopleServices {
    var store: MailStore { get }
    var results: (_ sessionId: String) -> ServerResultFetcher? { get }
    var scheduling: (_ sessionId: String) -> SchedulingSync? { get }
    var isOffline: () -> Bool { get }
}

extension EventEditorServices: PeopleServices {}
extension BookingServices: PeopleServices {}

/// The login whose contacts, teams and users are looked through.
nonisolated struct PeopleSource: Hashable, Sendable {
    let loginId: Int64
    let sessionId: String
    let server: URL?
    let hasTeams: Bool
}

extension EventCalendarGroup {
    nonisolated var people: PeopleSource {
        PeopleSource(loginId: loginId, sessionId: sessionId, server: server, hasTeams: features.contains(.teams))
    }
}
