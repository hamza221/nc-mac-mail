// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NextcloudUI
import Observation
import SwiftUI

/// An invitation in the user's calendar that nobody has answered, whether or not a mail came with it.
nonisolated struct WaitingInvitation: Identifiable, Equatable, Sendable {
    let object: CalendarObjectRecord
    /// `CalendarLogin.id`.
    let sessionId: String
    let title: String
    let organizer: String?
    /// The next time it happens.
    let date: EventDate
    /// Set when only this date of a series waits: the organiser moved it.
    let onlyDate: ICalRecurrenceID?
    let isRecurring: Bool

    var id: String { "\(object.id)/\(onlyDate?.rawValue ?? "")" }

    /// By the time they happen. An event with more than one open date is there once for each.
    static func all(
        in objects: [CalendarObjectRecord], logins: [CalendarLogin], now: Date, timeZone: TimeZone
    ) -> [WaitingInvitation] {
        var owners: [Int64: CalendarLogin] = [:]
        for login in logins { for calendar in login.calendars { owners[calendar.id] = login } }
        var seen = Set<String>()
        return objects.flatMap { object -> [WaitingInvitation] in
            guard let login = owners[object.calendarId], let calendar = try? ICalendar.parse(object.ics),
                // The same event in two calendars of one login is one question.
                seen.insert("\(login.id)|\(object.uid ?? object.href)").inserted
            else { return [] }
            return waiting(in: calendar, object, login, now: now, timeZone: timeZone)
        }
        .sorted { ($0.date.start, $0.id) < ($1.date.start, $1.id) }
    }

    private static func waiting(
        in calendar: ICalendar, _ object: CalendarObjectRecord, _ login: CalendarLogin, now: Date, timeZone: TimeZone
    ) -> [WaitingInvitation] {
        func isOpen(_ event: ICalEvent) -> Bool {
            guard event.status?.uppercased() != "CANCELLED",
                // Somebody without an email address invites under their address on the server.
                let organizer = event.organizer, organizer.email.map({ !login.addresses.contains($0) }) ?? true,
                let me = event.attendees.first(where: { $0.email.map(login.addresses.contains) ?? false })
            else { return false }
            return (me.partstat ?? .needsAction) == .needsAction
        }
        func row(_ event: ICalEvent, _ date: EventDate, onlyDate: ICalRecurrenceID?) -> WaitingInvitation {
            WaitingInvitation(
                object: object, sessionId: login.id,
                title: event.summary.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Untitled event"),
                organizer: event.organizer.flatMap { $0.commonName ?? $0.email }, date: date, onlyDate: onlyDate,
                isRecurring: event.component.property("RRULE") != nil || event.component.property("RDATE") != nil)
        }
        if let series = calendar.events.first(where: { $0.component.property("RECURRENCE-ID") == nil }),
            isOpen(series)
        {
            let next = InvitationReading.Version(calendar, series, timeZone: timeZone)
                .dates(from: now, timeZone: timeZone).first
            guard let next, next.end > now else { return [] }
            return [row(series, next, onlyDate: nil)]
        }
        return calendar.events.compactMap { event in
            guard let id = calendar.recurrenceID(of: event.component), isOpen(event),
                let date = InvitationReading.Version(calendar, event, timeZone: timeZone).date, date.end > now
            else { return nil }
            return row(event, date, onlyDate: id)
        }
    }
}

@MainActor
@Observable
final class WaitingInvitationsModel {
    private(set) var invitations: [WaitingInvitation] = []
    private(set) var busy: Set<WaitingInvitation.ID> = []
    private(set) var failure: String?

    /// Follows every login's calendars until cancelled.
    func run(store: MailStore, logins: [CalendarLogin], now: Date, timeZone: TimeZone) async {
        do {
            for try await objects in store.observeUnansweredCalendarObjects(
                endingAfter: Int64(now.timeIntervalSince1970))
            {
                let found = await Task.detached(priority: .userInitiated) {
                    WaitingInvitation.all(in: objects, logins: logins, now: now, timeZone: timeZone)
                }.value
                guard !Task.isCancelled else { return }
                if found != invitations { invitations = found }
            }
        } catch {
            calendarLog.error("waiting invitations stopped: \(RenderFailure.label(error), privacy: .public)")
        }
    }

    /// The row goes when the mirror says that it is answered.
    func answer(_ invitation: WaitingInvitation, _ partstat: ICalPartstat, shell: CalendarShell) async {
        busy.insert(invitation.id)
        defer { busy.remove(invitation.id) }
        failure = nil
        do {
            guard let writer = shell.writer(invitation.sessionId) else { throw CalendarActions.Failure.noQueue }
            let addresses = shell.catalog.logins.first { $0.id == invitation.sessionId }?.addresses ?? []
            try await writer.answer(invitation.object, as: partstat, addresses: addresses, on: invitation.onlyDate)
        } catch {
            calendarLog.error("answer failed: \(RenderFailure.label(error), privacy: .public)")
            failure = MessageCalendarModel.sentence(for: error)
        }
    }
}

/// "Waiting for your answer", on top of the agenda panel. Nothing at all when nothing waits.
struct WaitingInvitations: View {
    let shell: CalendarShell
    var now: Date?

    @State private var model = WaitingInvitationsModel()
    @State private var showsAll = false
    @Environment(\.ncTheme) private var theme

    /// The day below it is what the panel is for.
    private static let shownAtFirst = 2
    private static let height: CGFloat = 240

    private struct Source: Equatable {
        let logins: [CalendarLogin]
        let day: CivilDay
        let timeZone: TimeZone
    }

    private var rows: ArraySlice<WaitingInvitation> {
        model.invitations.prefix(showsAll ? model.invitations.count : Self.shownAtFirst)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            if !model.invitations.isEmpty {
                Text("Waiting for your answer").font(.subheadline.weight(theme.typography.element))
                    .accessibilityAddTraits(.isHeader)
                ScrollView {
                    VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
                        ForEach(rows) { row in
                            WaitingInvitationRow(invitation: row, model: model, shell: shell)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: Self.height)
                .fixedSize(horizontal: false, vertical: true)
                if model.invitations.count > Self.shownAtFirst {
                    Button(showsAll ? "Show fewer" : "Show all \(model.invitations.count)") { showsAll.toggle() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
                if let failure = model.failure {
                    Text(failure).font(.caption).foregroundStyle(theme.colors.error.element)
                }
                Divider()
            }
        }
        .task(
            id: Source(logins: shell.catalog.logins, day: shell.clock.today, timeZone: shell.clock.timeZone)
        ) {
            await model.run(
                store: shell.store, logins: shell.catalog.logins, now: now ?? .now, timeZone: shell.clock.timeZone)
        }
    }
}

private struct WaitingInvitationRow: View {
    let invitation: WaitingInvitation
    let model: WaitingInvitationsModel
    let shell: CalendarShell

    @State private var clashes: [CalendarClash] = []
    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    private var query: CalendarBusyQuery {
        CalendarBusyQuery(
            times: [invitation.date.interval], uid: invitation.object.uid, logins: shell.catalog.logins,
            timeZone: shell.clock.timeZone)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
            Button {
                shell.showInAgenda(invitation.date.interval, isAllDay: invitation.date.isAllDay)
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: invitation.title).font(.callout.weight(theme.typography.element)).lineLimit(1)
                    Text(verbatim: details).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show this day in the agenda")
            .accessibilityHint(Text("Shows this day in the agenda"))
            if !clashes.isEmpty { ClashLine(text: ClashText.overlaps(clashes), isClash: true).font(.caption) }
            HStack(spacing: theme.metrics.spacing.tight) {
                answer("Accept", .accepted)
                answer("Maybe", .tentative)
                answer("Decline", .declined)
            }
            .controlSize(.small)
            .disabled(model.busy.contains(invitation.id))
        }
        .task(id: query) { await shell.followBusy(query) { clashes = $0.first ?? [] } }
    }

    private func answer(_ title: LocalizedStringResource, _ partstat: ICalPartstat) -> some View {
        Button {
            Task { await model.answer(invitation, partstat, shell: shell) }
        } label: {
            Text(title)
        }
        // Three buttons of the same name in every row.
        .accessibilityLabel(Text("\(String(localized: title)): \(invitation.title)"))
    }

    /// When, whether that is one of several, who asks, and in which login.
    private var details: String {
        var parts = [shell.when(locale).moment(invitation.date.start, hasTime: !invitation.date.isAllDay)]
        if invitation.isRecurring { parts.append(String(localized: "Repeats")) }
        if let organizer = invitation.organizer { parts.append(organizer) }
        if shell.catalog.logins.count > 1,
            let login = CalendarListSections.titles(of: shell.catalog.logins)[invitation.object.loginId(in: shell)]
        {
            parts.append(login)
        }
        return parts.joined(separator: " · ")
    }
}

extension CalendarObjectRecord {
    @MainActor
    fileprivate func loginId(in shell: CalendarShell) -> Int64 {
        shell.catalog.logins.lazy.flatMap(\.calendars).first { $0.id == calendarId }?.loginId ?? 0
    }
}
