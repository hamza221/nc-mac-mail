// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NextcloudUI
import SwiftUI

/// "Menu tasting, tomorrow at 10:00" under the subject of a conversation that is about an event.
///
/// Only for more than one message: a message alone has its card, which says the same.
struct ThreadEventLine: View {
    let model: MessageViewModel

    @Environment(AppSession.self) private var session: AppSession?
    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme
    @State private var event: (title: String, date: EventDate)?

    private struct Key: Hashable {
        let messages: [Int64]
        let loginId: Int64?
        let timeZone: TimeZone?
    }

    private var shell: CalendarShell? {
        guard model.thread.count > 1, let shell = session?.calendar, shell.isInMail else { return nil }
        return shell
    }

    var body: some View {
        // Something is always there to hang the task on.
        VStack(alignment: .leading, spacing: 0) {
            if let shell, let event {
                Button {
                    shell.showInAgenda(event.date.interval, isAllDay: event.date.isAllDay)
                } label: {
                    HStack(spacing: theme.metrics.spacing.tight) {
                        MailSymbol.calendar.view(size: .small, label: .decorative)
                        Text("\(event.title), \(when(event.date, shell))").lineLimit(1).truncationMode(.middle)
                    }
                }
                .buttonStyle(.tertiary)
                .help("Show this day in the agenda")
                .accessibilityHint(Text("Shows this day in the agenda"))
                .padding(.horizontal, theme.metrics.spacing.loose)
                .padding(.bottom, theme.metrics.spacing.standard)
            }
        }
        .task(
            id: Key(
                messages: shell == nil ? [] : model.thread.map(\.id), loginId: model.resolvedLoginId,
                timeZone: shell?.clock.timeZone)
        ) {
            await follow()
        }
    }

    private func when(_ date: EventDate, _ shell: CalendarShell) -> String {
        shell.when(locale).relative(date.start, hasTime: !date.isAllDay, now: .now)
    }

    private func follow() async {
        event = nil
        guard let shell, let loginId = model.resolvedLoginId else { return }
        do {
            for try await objects in shell.store.observeCalendarObjects(
                invitedBy: model.thread.map(\.id), loginId: loginId)
            {
                event = Self.event(in: objects, now: .now, timeZone: shell.clock.timeZone)
            }
        } catch {
            calendarLog.error("thread event stopped: \(RenderFailure.label(error), privacy: .public)")
        }
    }

    /// The next one of the events, or the last when all are over.
    static func event(
        in objects: [CalendarObjectRecord], now: Date, timeZone: TimeZone
    ) -> (title: String, date: EventDate)? {
        let events = objects.compactMap { object -> (title: String, date: EventDate)? in
            guard object.status != "CANCELLED", let calendar = try? ICalendar.parse(object.ics),
                let event = calendar.events.first(where: { $0.component.property("RECURRENCE-ID") == nil })
                    ?? calendar.events.first,
                let date = InvitationReading.Version(calendar, event, timeZone: timeZone)
                    .dates(from: now, timeZone: timeZone).first
            else { return nil }
            let title = event.summary.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Untitled event")
            return (title, date)
        }
        return events.filter { $0.date.end > now }.min { $0.date.start < $1.date.start }
            ?? events.max { $0.date.start < $1.date.start }
    }
}

/// The mail about an event, in its summary: the messages of its invitation, and the answers that
/// only came by mail.
struct EventMailSection: View {
    let objectId: Int64
    let loginId: Int64
    let shell: CalendarShell

    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme
    @State private var mail = EventMail()

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
            if let guests = mail.guests {
                Text(InvitationSummary.text(guests)).foregroundStyle(.secondary)
            }
            if !mail.messages.isEmpty {
                Text("Messages").font(.caption).foregroundStyle(.secondary)
                ForEach(mail.messages) { message in
                    Button {
                        SystemEvents.shared.post(.message(message.id))
                    } label: {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(
                                verbatim: message.subject.flatMap { $0.isEmpty ? nil : $0 }
                                    ?? String(localized: "No subject")
                            )
                            .lineLimit(1)
                            Text(verbatim: "\(message.fromLabel ?? message.fromEmail ?? "") · \(sent(message))")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Opens this message"))
                }
            }
        }
        .task(id: objectId) {
            guard let object = try? await shell.store.calendarObject(id: objectId), let uid = object.uid else { return }
            let addresses =
                shell.catalog.logins
                .first { $0.calendars.contains { $0.id == object.calendarId } }?.addresses ?? []
            do {
                for try await rows in shell.store.observeInvitationMessages(uid: uid, loginId: loginId) {
                    mail = EventMail(object, rows, addresses: addresses, timeZone: shell.clock.timeZone)
                }
            } catch {
                calendarLog.error("event mail stopped: \(RenderFailure.label(error), privacy: .public)")
            }
        }
    }

    private func sent(_ message: InvitationMessageRecord) -> String {
        shell.when(locale).day(Date(timeIntervalSince1970: TimeInterval(message.sentAt)))
    }
}

/// What mail knows about one event.
nonisolated struct EventMail: Equatable {
    /// Newest first, each message once however many folders it is in.
    var messages: [InvitationMessageRecord] = []
    /// Only when a REPLY says something the event does not: the summary lists the people itself.
    var guests: InvitationReading.Guests?

    static let limit = 5

    init() {}

    init(
        _ object: CalendarObjectRecord, _ rows: [InvitationMessageRecord], addresses: Set<String>, timeZone: TimeZone
    ) {
        var seen = Set<String>()
        messages = Array(
            rows.reversed().filter { seen.insert($0.messageId ?? "\($0.id)").inserted }.prefix(Self.limit))
        guard let calendar = try? ICalendar.parse(object.ics), let event = calendar.events.first else { return }
        let version = InvitationReading.Version(calendar, event, timeZone: timeZone)
        let replies = rows.compactMap(InvitationReading.Mail.init).filter { $0.invitation.method == .reply }
        let known = InvitationReading.guests(of: version, replies: [], isKnown: true, addresses: addresses)
        let all = InvitationReading.guests(of: version, replies: replies, isKnown: true, addresses: addresses)
        guests = all == known ? nil : all
    }
}
