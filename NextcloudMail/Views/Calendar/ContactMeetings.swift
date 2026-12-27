// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import NextcloudUI
import SwiftUI

/// The meetings on either side of now that the user has with somebody.
nonisolated struct ContactMeetingPair: Equatable, Sendable {
    var next: CalendarEvent?
    var last: CalendarEvent?

    init() {}

    /// Meetings of the user's own calendars that neither of the two declined. One that is going on
    /// is the next.
    ///
    /// - Parameter addresses: every address of the person, in any case.
    init(in entries: some Collection<CalendarEventEntry>, with addresses: [String], now: Date) {
        let theirs = Set(addresses.map { $0.lowercased() })
        let meetings = entries.filter { entry in
            let details = entry.event.details
            guard entry.calendar.group == .own, details.kind == .event, details.status != .cancelled,
                entry.ownAnswer != .declined
            else { return false }
            if let guest = details.attendees.first(where: { $0.email.map(theirs.contains) ?? false }) {
                return guest.answer != .declined
            }
            return details.organizer?.email.map(theirs.contains) ?? false
        }.map(\.event)
        next = meetings.filter { $0.end > now }.min { ($0.start, $0.id) < ($1.start, $1.id) }
        last = meetings.filter { $0.end <= now }.max { ($0.start, $0.id) < ($1.start, $1.id) }
    }
}

/// "Next meeting" and "Last meeting" on a contact card, with "Schedule meeting" under them.
struct ContactMeetings: View {
    /// Every address of the person, the one to invite first.
    let addresses: [String]
    let name: String?
    /// The mail account the card belongs to. Nil: the first login.
    var accountId: Int64?
    var now: Date?

    @Environment(AppSession.self) private var session
    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme
    @State private var meetings = ContactMeetingPair()

    private struct Key: Hashable {
        let addresses: [String]
        let logins: [CalendarLogin]
        let timeZone: TimeZone
    }

    /// A year either way.
    private static let reach: TimeInterval = 366 * 86_400

    private var shell: CalendarShell { session.calendar }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            if shell.isInMail {
                if let next = meetings.next { row("Next meeting", next) }
                if let last = meetings.last { row("Last meeting", last) }
            }
            if shell.canCreateEvents, let email = addresses.first {
                Button("Schedule meeting") {
                    shell.scheduleMeeting(with: [EventSeed.Person(email: email, name: name)], accountId: accountId)
                }
                .buttonStyle(.secondary)
            }
        }
        .task(
            id: Key(
                addresses: addresses, logins: shell.isInMail ? shell.catalog.logins : [],
                timeZone: shell.clock.timeZone)
        ) {
            await follow()
        }
    }

    private func row(_ title: LocalizedStringKey, _ event: CalendarEvent) -> some View {
        Button {
            shell.showInAgenda(
                DateInterval(start: event.start, end: max(event.start, event.end)), isAllDay: event.isAllDay)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: theme.metrics.spacing.tight) {
                    Text(
                        verbatim: event.details.title.isEmpty
                            ? String(localized: "Untitled event") : event.details.title
                    )
                    .lineLimit(1)
                    Spacer(minLength: theme.metrics.spacing.standard)
                    Text(
                        verbatim: shell.when(locale).relative(
                            event.start, hasTime: !event.isAllDay, now: now ?? .now)
                    )
                    .foregroundStyle(.secondary)
                    .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text("Shows this day in the agenda"))
    }

    private func follow() async {
        guard shell.isInMail, !addresses.isEmpty else {
            meetings = ContactMeetingPair()
            return
        }
        let now = now ?? .now
        let query = CalendarEventsQuery(
            interval: DateInterval(start: now.addingTimeInterval(-Self.reach), duration: 2 * Self.reach),
            timeZone: shell.clock.timeZone, logins: shell.catalog.logins)
        let since = Int64(query.interval.start.timeIntervalSince1970)
        do {
            for try await objects in shell.store.observeCalendarObjects(withAnyOf: addresses, endingAfter: since) {
                guard let snapshot = await shell.expander.snapshot(of: objects, for: query) else { return }
                meetings = ContactMeetingPair(in: snapshot.entries.values, with: addresses, now: now)
            }
        } catch {
            calendarLog.error("meetings with a contact stopped: \(RenderFailure.label(error), privacy: .public)")
        }
    }
}
