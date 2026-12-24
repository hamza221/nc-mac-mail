// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Combine
import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI

/// The calendar in the expanded message (§5.9): the date it names, the iMIP card, the itinerary
/// cards and `.ics` attachment import, each only when it applies. It tells the agenda panel what the
/// message is about, and does what the ⋯ menu's calendar entries ask for.
/// See [ux-spec.md](../../../docs/product/ux-spec.md#calendar-in-mail-ws-56).
struct MessageCalendarCards: View {
    let model: MessageViewModel

    @Environment(\.ncTheme) private var theme
    /// Not there in a test that shows only a message.
    @Environment(AppSession.self) private var session: AppSession?
    @State private var calendar: MessageCalendarModel?
    @State private var isCreatingTask = false
    @State private var isGenerating = false

    /// Nil when mail says nothing about the calendar.
    private var shell: CalendarShell? { session.map(\.calendar).flatMap { $0.isInMail ? $0 : nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            if let calendar {
                if let shell, let date = calendar.foundDate, let header = model.header {
                    MessageDateChip(date: date, clashes: calendar.clashes?.first, messageId: header.messageId, shell: shell)
                }
                ForEach(calendar.invitations) { invitation in
                    InvitationCard(invitation: invitation, model: calendar, shell: shell)
                }
                if !calendar.itinerary.isEmpty {
                    ItineraryCards(entries: calendar.itinerary, model: calendar)
                }
                ForEach(calendar.calendarAttachments, id: \.attachmentId) { attachment in
                    CalendarAttachmentImport(attachment: attachment, model: calendar)
                }
                if isGenerating {
                    HStack(spacing: theme.metrics.spacing.standard) {
                        ProgressView().controlSize(.small)
                        Text("Generating event details…").font(.caption).foregroundStyle(.secondary)
                    }
                } else if let failure = calendar.failure {
                    Text(failure)
                        .font(.caption)
                        .foregroundStyle(theme.colors.error.element)
                } else if let notice = calendar.notice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task(id: contextKey) {
            guard let context = currentContext else { return }
            let calendar = self.calendar ?? MessageCalendarModel(services: model.services)
            self.calendar = calendar
            await calendar.run(context)
        }
        .task(id: busyQuery) {
            guard let calendar, let shell, let busyQuery else {
                calendar?.set(clashes: nil)
                return
            }
            await shell.followBusy(busyQuery) { calendar.set(clashes: $0) }
        }
        .onChange(of: focus, initial: true) {
            guard let calendar, let focus, let shell = session?.calendar else { return }
            calendar.publish(to: shell.focus, openMessage: focus.openMessage)
        }
        .onReceive(NotificationCenter.default.publisher(for: CalendarRequest.notification)) { note in
            guard let asked = CalendarRequest(note), asked.messageId == model.header?.messageId else { return }
            perform(asked.kind)
        }
        .sheet(isPresented: $isCreatingTask) {
            if let calendar { TaskSheet(message: model, calendar: calendar) }
        }
    }

    private func perform(_ kind: CalendarRequest.Kind) {
        guard let header = model.header else { return }
        switch kind {
        case .task: isCreatingTask = true
        case .event: session?.calendar.createEvent(from: header.messageId)
        case .meeting:
            guard let session, !isGenerating else { return }
            isGenerating = true
            Task {
                defer { isGenerating = false }
                // Offline there is nobody to ask; an answer from before is still used.
                let suggestion = await MeetingSuggestion.request(
                    for: header.messageId, of: model, waits: !session.status.isOffline)
                guard model.header?.messageId == header.messageId else { return }
                await session.calendar.openEditor(from: header.messageId, details: .meeting(suggestion))
            }
        }
    }

    private var currentContext: MessageCalendarModel.Context? {
        guard let header = model.header, let loginId = model.resolvedLoginId else { return nil }
        return MessageCalendarModel.Context(
            messageId: header.messageId, remoteId: header.remoteId, accountId: header.accountId, loginId: loginId,
            subject: header.subject, sentAt: header.sentAt)
    }

    /// Restarts the observations when the expanded message changes or its login resolves.
    private var contextKey: String {
        "\(model.header?.messageId ?? -1)|\(model.resolvedLoginId ?? -1)"
    }

    private var busyQuery: CalendarBusyQuery? {
        guard let shell, let calendar, !calendar.busyTimes.isEmpty else { return nil }
        return CalendarBusyQuery(
            times: calendar.busyTimes, uid: calendar.busyUID, logins: shell.catalog.logins,
            timeZone: shell.clock.timeZone)
    }

    private struct Focus: Equatable {
        /// What the list has open. Another message of its thread may be the expanded one.
        let openMessage: Int64
        let day: Date?
        let proposal: CalendarGridItem?
    }

    private var focus: Focus? {
        guard let calendar, let openMessage = model.selectedId else { return nil }
        return Focus(openMessage: openMessage, day: calendar.day, proposal: calendar.proposal)
    }
}

/// "Create event", "Reply with meeting" or "Create task" for one message, asked for by the ⋯ menu
/// and done by that message's `MessageCalendarCards`. A notification rather than a binding: the
/// menu and the cards are siblings in a view WS-30 owns, and each takes one line there.
struct CalendarRequest: Equatable {
    enum Kind: String {
        case event
        case meeting
        case task
    }

    static let notification = Notification.Name("com.nextcloud.mail.calendarRequest")

    var messageId: Int64
    var kind: Kind

    init(messageId: Int64, kind: Kind) {
        self.messageId = messageId
        self.kind = kind
    }

    init?(_ note: Notification) {
        guard let messageId = note.userInfo?["messageId"] as? Int64,
            let raw = note.userInfo?["kind"] as? String, let kind = Kind(rawValue: raw)
        else { return nil }
        self.init(messageId: messageId, kind: kind)
    }

    func post() {
        NotificationCenter.default.post(
            name: Self.notification, object: nil, userInfo: ["messageId": messageId, "kind": kind.rawValue])
    }
}

/// The ⋯ menu's calendar entries, in the web's place: after "Edit as new message". The first two
/// need an editor to open.
struct CalendarMenuItems: View {
    let messageId: Int64

    @Environment(AppSession.self) private var session: AppSession?

    var body: some View {
        if session?.calendar.canCreateEvents == true {
            Button("Create event") { CalendarRequest(messageId: messageId, kind: .event).post() }
            Button("Reply with meeting") { CalendarRequest(messageId: messageId, kind: .meeting).post() }
        }
        Button("Create task") { CalendarRequest(messageId: messageId, kind: .task).post() }
    }
}

/// A calendar choice, by name, over the mirror's calendar list.
struct CalendarPicker: View {
    let title: LocalizedStringKey
    let calendars: [CalendarRecord]
    @Binding var selection: Int64?

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(calendars, id: \.id) { calendar in
                Text(verbatim: calendar.displayName ?? calendar.url).tag(calendar.id)
            }
        }
    }
}
