// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI

/// The doors the editor needs into the app. No view and no model of the editor sends a request.
@MainActor
struct EventEditorServices {
    let store: MailStore
    let clock: CalendarClock
    let logins: () -> [CalendarLogin]
    /// Queues a login's edits; nil when it is not running.
    let writer: (_ sessionId: String) -> CalendarWriter?
    /// A login's Files, for attachments.
    var files: (_ sessionId: String) -> FilesListingSync? = { _ in nil }
    var results: (_ sessionId: String) -> ServerResultFetcher? = { _ in nil }
    /// A login's questions about people, times, rooms and Talk.
    var scheduling: (_ sessionId: String) -> SchedulingSync? = { _ in nil }
    var isOffline: () -> Bool = { false }
    var now: () -> Date = { .now }
    /// The default reminders, and where attached files go.
    var preferences: () -> CalendarPreferences = { CalendarPreferences() }
}

/// A calendar as the editor offers it.
nonisolated struct EventCalendarChoice: Identifiable, Hashable, Sendable {
    let info: CalendarInfo
    let sessionId: String
    /// Takes changes, and takes events.
    let isWritable: Bool
    let isDefault: Bool
    /// Events here never make the user busy.
    let isTransparent: Bool
    /// Of a new event, in seconds from its start: the calendar's own, else the one chosen for all.
    let reminder: Int?
    let allDayReminder: Int?
    /// Whoever delegated this calendar, with an address to invite from. Nil when it is not delegated, and
    /// when they have none.
    let delegator: EventOrganizer?
    /// Every address of whoever delegated it, lowercased. Nil when it is not delegated, and when the mirror
    /// has not read them.
    let delegatorAddresses: Set<String>?
    /// The principal of whoever shared this calendar with the user.
    let owner: String?

    var id: Int64 { info.id }

    var isDelegated: Bool { if case .delegated = info.group { true } else { false } }
}

/// One login's calendars, with what the editor needs to know about the login.
nonisolated struct EventCalendarGroup: Identifiable, Hashable, Sendable {
    let loginId: Int64
    let sessionId: String
    /// Names the login where there are several.
    let title: String
    let server: URL?
    /// The user's own addresses, lowercased.
    let addresses: Set<String>
    /// The address to invite from.
    let ownEmail: String?
    let ownName: String?
    /// Whether the web calendar can open a link to one event.
    var hasEventLinks: Bool { features.contains(.eventLinks) }
    /// What the server can do. Nothing while that is not known.
    let features: Set<ServerFeature>
    let calendars: [EventCalendarChoice]

    var id: Int64 { loginId }
}

extension EventEditorServices {
    /// Every calendar that holds events, the read-only ones included: an event of one can be read.
    func calendars() async throws -> [EventCalendarGroup] {
        let logins = logins()
        let titles = CalendarListSections.titles(of: logins)
        let preferences = self.preferences()
        var groups: [EventCalendarGroup] = []
        for login in logins {
            guard let loginId = login.calendars.first?.loginId else { continue }
            let snapshot = try await store.serverSnapshot(loginId: loginId)?.snapshot
            let features = Set(ServerFeature.allCases.filter { $0.isAvailable(on: snapshot) })
            let hasReminders = features.contains(.defaultCalendarAlarms)
            let row = try await store.logins().first { $0.id == loginId }
            let account = try await account(of: row, among: login.addresses)
            let calendars = try await store.calendars(loginId: loginId).filter(\.supportsEvents)
            groups.append(
                EventCalendarGroup(
                    loginId: loginId, sessionId: login.id, title: titles[loginId] ?? login.loginName,
                    server: (row?.serverURL).flatMap(URL.init(string:)), addresses: login.addresses,
                    ownEmail: account?.emailAddress.lowercased() ?? login.addresses.min(), ownName: account?.name,
                    features: features,
                    calendars: calendars.compactMap { record in
                        CalendarInfo(record).map { info in
                            let delegated = info.delegatorURL.flatMap { login.delegators[$0] }
                            return EventCalendarChoice(
                                info: info, sessionId: login.id, isWritable: record.isWritable,
                                isDefault: record.isDefaultSchedule, isTransparent: record.isTransparent,
                                reminder: (hasReminders ? record.defaultAlarmPartDay : nil) ?? preferences.reminder,
                                allDayReminder: (hasReminders ? record.defaultAlarmFullDay : nil)
                                    ?? preferences.allDayReminder,
                                delegator: delegated?.min().map {
                                    EventOrganizer(email: $0, name: Self.name(ofDelegator: record, among: calendars))
                                },
                                delegatorAddresses: delegated,
                                owner: info.group == .shared ? record.sharedBy : nil)
                        }
                    }))
        }
        return groups
    }

    /// The mirror has names of calendars' owners. In a delegator's home that is mostly the delegator, but a
    /// calendar somebody shared with them is there as well.
    private static func name(ofDelegator calendar: CalendarRecord, among calendars: [CalendarRecord]) -> String? {
        guard let home = calendar.delegatorURL else { return nil }
        let id = home.split(separator: "/").last
        return calendars.first { other in
            other.delegatorURL == home && other.sharedBy?.split(separator: "/").last == id
        }?.ownerName
    }

    /// The mail account whose address the calendar server knows as the user's. The server only
    /// sends invitations for that one, and the principal's list of addresses has no order.
    private func account(of login: LoginRecord?, among addresses: Set<String>) async throws -> AccountRecord? {
        guard let login else { return nil }
        let accounts = try await store.accounts().filter {
            $0.serverURL == login.serverURL && $0.loginName == login.loginName
        }
        return accounts.first { addresses.contains($0.emailAddress.lowercased()) }
    }
}
