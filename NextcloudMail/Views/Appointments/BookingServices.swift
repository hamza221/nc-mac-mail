// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailStore
import NCMailSync

/// The doors appointments and proposals need into the app. Nothing in their views sends a request.
@MainActor
struct BookingServices {
    let store: MailStore
    let clock: CalendarClock
    let logins: () -> [CalendarLogin]
    let features: CalendarFeatures
    /// What the user's own events are drawn with, where times are picked among them.
    let makeSource: () -> CalendarEventsSource
    let display: () -> CalendarDisplay
    /// Asks for a list, which arrives as a row. By ``CalendarLogin/id``, as everything below. False
    /// when that login is not running yet.
    var refresh: (_ sessionId: String, BookingList) async -> Bool = { _, _ in true }
    var run: (_ sessionId: String, BookingCommand) async -> CommandOutcome = { _, _ in .failure(.notFound) }
    var results: (_ sessionId: String) -> ServerResultFetcher? = { _ in nil }
    /// A login's questions about people and when they are busy.
    var scheduling: (_ sessionId: String) -> SchedulingSync? = { _ in nil }
    var isOffline: () -> Bool = { false }
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var copy: (URL) -> Void = {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString($0.absoluteString, forType: .string)
    }
}

extension BookingServices {
    init(shell: CalendarShell) {
        self.init(
            store: shell.store, clock: shell.clock, logins: { [catalog = shell.catalog] in catalog.logins },
            features: shell.features,
            makeSource: { [weak shell, store = shell.store] in
                shell?.makeSource() ?? CalendarEventsSource(store: store, expander: CalendarExpander())
            }, display: { [weak shell] in shell?.display ?? CalendarDisplay() })
    }
}

/// A login as appointments and proposals name it.
nonisolated struct BookingAccount: Identifiable, Hashable, Sendable {
    let sessionId: String
    let loginId: Int64
    /// Nil with one login, whose name would say nothing.
    let title: String?
    let server: URL?
    /// The server invites with the user's address, and offers nothing without one.
    let hasEmail: Bool

    var id: String { sessionId }

    /// Where the address is entered.
    var settingsPage: URL? { server.map { $0.appending(path: "index.php/settings/user") } }

    func bookingPage(_ config: AppointmentConfig) -> URL? {
        server.flatMap { CalendarWebLinks.appointment(config.token, on: $0) }
    }
}

/// A page where others book, ready to be put into a message.
nonisolated struct BookingLink: Identifiable, Hashable, Sendable {
    /// The server's.
    let id: Int
    let loginId: Int64
    let name: String
    let minutes: Int
    let url: URL
}

/// A calendar as an appointment names it: by the last part of its address.
nonisolated struct BookingCalendar: Identifiable, Hashable, Sendable {
    let uri: String
    let info: CalendarInfo
    let isDefault: Bool

    var id: String { uri }

    init?(_ record: CalendarRecord) {
        // One that somebody delegated is in their home, where the server does not look.
        guard record.supportsEvents, record.delegatorURL == nil, let info = CalendarInfo(record),
            let last = record.url.split(separator: "/").last
        else { return nil }
        uri = String(last).removingPercentEncoding ?? String(last)
        self.info = info
        isDefault = record.isDefaultSchedule
    }

    /// What a new appointment books into: the default calendar, else the first of the user's own.
    static func preferred(_ calendars: [BookingCalendar]) -> BookingCalendar? {
        let writable = calendars.filter(\.info.isWritable)
        return writable.first(where: \.isDefault) ?? writable.first { $0.info.group == .own } ?? writable.first
    }
}
