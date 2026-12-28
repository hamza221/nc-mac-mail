// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI

// Buttons sit beside each `NCNoteCard` rather than inside it: the card combines its
// children for VoiceOver, which makes a control inside it unreachable (library-feedback.md,
// WS-09).

// MARK: - iMIP

/// One invitation, reply or cancellation — the web's `Imip.vue`, with what the calendar knows
/// ([ux-spec.md](../../../docs/product/ux-spec.md#invitation-card)).
struct InvitationCard: View {
    let invitation: CalendarInvitation
    let model: MessageCalendarModel
    /// Nil hides what the card says about the user's other events.
    var shell: CalendarShell?

    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme
    @State private var showsMoreOptions = false
    @State private var isChangingAnswer = false
    @State private var comment = ""
    @State private var calendarId: Int64?
    @State private var sendReply = true
    /// The one date of a series to answer for. Nil is all of them.
    @State private var date: ICalRecurrenceID?

    private var when: EventWhen {
        shell?.when(locale) ?? EventWhen(calendar: .current, locale: locale)
    }

    var body: some View {
        if let reading = model.readings[invitation.id] {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
                NCNoteCard(conflict == nil ? role(for: reading.state) : .warning, title: headline(for: reading)) {
                    InvitationSummary(reading: reading, when: when)
                }
                if reading.isOutdated, reading.state != .cancelled {
                    hint("This message is out of date. The event has changed since.")
                }
                if let conflict {
                    // The answer above is the one that was not taken. First this, then another answer.
                    refusal(conflict.0, uid: conflict.uid)
                } else {
                    if let clash = clash(reading) { ClashLine(text: clash.text, isClash: clash.isClash) }
                    answering(reading)
                }
            }
            .onAppear { calendarId = calendarId ?? CalendarObjects.preferred(model.eventCalendars)?.id }
        }
    }

    private var conflict: (CalendarConflict, uid: String)? {
        invitation.uid.flatMap { uid in model.conflicts[uid].map { ($0, uid) } }
    }

    @ViewBuilder
    private func answering(_ reading: InvitationReading) -> some View {
        switch reading.state {
        case .invited, .uninvited:
            buttons(reading)
        case .answered:
            if isChangingAnswer {
                buttons(reading)
            } else if let last = reading.dates.last, last.end > model.now() {
                Button("Change answer") { isChangingAnswer = true }.buttonStyle(.tertiary)
            }
        case .past, .uninvitedPast:
            hint("This message has an attached invitation but the invitation dates are in the past")
        case .notAttendee:
            hint(
                "This message has an attached invitation but the invitation does not contain a participant that matches any configured mail account address"
            )
        case .replied, .updated, .cancelled, .informational:
            EmptyView()
        }
    }

    @ViewBuilder
    private func buttons(_ reading: InvitationReading) -> some View {
        if reading.isRecurring, reading.dates.count > 1 {
            Picker("Answer for", selection: $date) {
                Text("All dates").tag(ICalRecurrenceID?.none)
                Divider()
                ForEach(reading.dates) { date in
                    Text(verbatim: when.moment(date.start, hasTime: !date.isAllDay)).tag(Optional(date.id))
                }
            }
            .fixedSize()
        }
        if showsMoreOptions { moreOptions(reading) }
        HStack(spacing: theme.metrics.spacing.standard) {
            Button("Accept") { answer(.accepted) }.buttonStyle(.secondary)
            Button("Maybe") { answer(.tentative) }.buttonStyle(.tertiary)
            Button("Decline") { answer(.declined) }.buttonStyle(.tertiary)
            Button(showsMoreOptions ? "Fewer options" : "More options") { showsMoreOptions.toggle() }
                .buttonStyle(.tertiary)
            if isBusy { ProgressView().controlSize(.small) }
        }
        .disabled(isBusy || target == nil)
        if let missing = model.missingEventCalendar {
            Text(verbatim: missing.reason).font(.caption)
            Text(MissingEventCalendar.recovery).font(.caption).foregroundStyle(.secondary)
            OpenCalendarButton(server: model.services.server).buttonStyle(.tertiary)
        }
    }

    @ViewBuilder
    private func moreOptions(_ reading: InvitationReading) -> some View {
        if let id = reading.calendarId {
            let name = model.calendars.first { $0.id == id }?.displayName ?? ""
            hint("Your answer updates the event in your calendar “\(name)”.")
        } else {
            switch model.answerTarget {
            case .serverCopy:
                hint("Your mail account adds invitations to your calendar, so your answer updates that event.")
            case .choice(let calendars):
                CalendarPicker(title: "Save to", calendars: calendars, selection: $calendarId)
                    .frame(maxWidth: 320)
            case .only(let calendar):
                LabeledContent("Save to") { Text(verbatim: calendar.displayName ?? calendar.url) }
            case .none:
                EmptyView()
            }
        }
        Toggle("Send a reply to the organizer", isOn: $sendReply)
        if sendReply {
            TextField("Comment", text: $comment, axis: .vertical)
                .lineLimit(3...6)
                .frame(maxWidth: 480)
        }
    }

    private func refusal(_ conflict: CalendarConflict, uid: String) -> some View {
        HStack(spacing: theme.metrics.spacing.standard) {
            Text("Your answer could not be saved.").foregroundStyle(theme.colors.error.element)
            Button("Try again") { Task { await model.resolve(conflict, keeping: .mine, uid: uid) } }
                .buttonStyle(.tertiary)
            Button("Discard") { Task { await model.resolve(conflict, keeping: .theirs, uid: uid) } }
                .buttonStyle(.tertiary)
        }
        .font(.callout)
        .disabled(isBusy)
    }

    /// What is in the way: for the picked date, for every date shown, or for the one there is.
    private func clash(_ reading: InvitationReading) -> (text: String, isClash: Bool)? {
        guard shell != nil, invitation == model.invitations.first, let clashes = model.clashes,
            clashes.count == model.busyTimes.count, !clashes.isEmpty
        else { return nil }
        let isOpen: Bool
        switch reading.state {
        case .invited, .uninvited: isOpen = true
        case .answered(.declined): return nil
        case .answered: isOpen = isChangingAnswer
        default: return nil
        }
        let text: String
        let isClash: Bool
        if let index = reading.dates.firstIndex(where: { $0.id == date }) ?? (clashes.count == 1 ? 0 : nil),
            clashes.indices.contains(index)
        {
            isClash = !clashes[index].isEmpty
            text = isClash ? ClashText.overlaps(clashes[index]) : String(localized: "You are free then")
        } else {
            isClash = clashes.contains { !$0.isEmpty }
            text = ClashText.overlaps(clashes, on: reading.dates.map(\.start), when: when)
        }
        // Somebody who has accepted does not need to be told that they can.
        return isClash || isOpen ? (text, isClash) : nil
    }

    private var isBusy: Bool { invitation.uid.map(model.busy.contains) ?? false }

    private var target: CalendarRecord? { model.answerCalendar(selected: calendarId) }

    private func answer(_ partstat: ICalPartstat) {
        let (note, date, reply) = (comment, date, sendReply)
        Task {
            await model.answer(invitation, partstat, comment: note, sendReply: reply, on: date, in: target)
            guard model.failure == nil else { return }
            isChangingAnswer = false
            showsMoreOptions = false
            self.date = nil
            comment = ""
            sendReply = true
        }
    }

    private func hint(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func role(for state: CalendarInvitation.State) -> NCNoteCard<InvitationSummary>.Role {
        switch state {
        case .cancelled: .error
        case .answered(.declined): .warning
        case .answered: .success
        default: .info
        }
    }

    private func headline(for reading: InvitationReading) -> LocalizedStringResource {
        switch reading.state {
        case .invited, .past:
            if reading.change != nil && !reading.isOutdated {
                "An event you are invited to has changed"
            } else if let address = reading.subject.invitedAddress(in: model.addresses, receivedBy: model.guest) {
                "\(address) has been invited to this event"
            } else {
                "You have been invited to an event"
            }
        case .uninvited, .uninvitedPast:
            if sendReply {
                "You are not on the guest list. Your response is mailed to the organizer, whose calendar decides whether to add you."
            } else {
                "You are not on the guest list. Your answer will only be saved to your calendar."
            }
        case .answered(.accepted): "You accepted this invitation"
        case .answered(.tentative): "You answered “Maybe” to this invitation"
        case .answered(.declined): "You declined this invitation"
        case .answered: "You already reacted to this invitation"
        case .notAttendee, .informational: "Calendar event"
        case .replied(let name, .accepted?): "\(name) accepted your invitation"
        case .replied(let name, .tentative?): "\(name) answered “Maybe” to your invitation"
        case .replied(let name, .declined?): "\(name) declined your invitation"
        case .replied(let name, _): "\(name) reacted to your invitation"
        case .updated: "This event was updated"
        case .cancelled: "This event was cancelled"
        }
    }
}

/// The way out of ``MissingEventCalendar``: calendars are made in Nextcloud Calendar.
struct OpenCalendarButton: View {
    let server: URL

    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Open Nextcloud Calendar") { openURL(CalendarObjects.webURL(server: server)) }
    }
}

/// The event's title, time, place and people — the web's `EventData.vue` — with what changed
/// struck through beside what it is now.
struct InvitationSummary: View {
    let reading: InvitationReading
    let when: EventWhen

    // All of it in the card's own colour: the shades SwiftUI derives from that are too faint to read on
    // the card.
    @Environment(\.ncTheme) private var theme

    private var event: ICalEvent { reading.event }
    private var isCancelled: Bool { reading.state == .cancelled }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
            changed(reading.change?.title, to: event.summary, font: .headline)
            if let date = reading.dates.first {
                changed(reading.change?.time.map(when.full), to: when.full(date))
            }
            if reading.isRecurring { Text("Repeats") }
            ForEach(reading.answeredDates.prefix(3)) { answered in
                Text(verbatim: "\(when.day(answered.date.start)): \(Self.word(answered.partstat))")
            }
            changed(reading.change?.location, to: event.location)
            if let organizer = event.organizer {
                Text("Organizer: \(organizer.commonName ?? organizer.email ?? organizer.uri)")
            }
            if let guests = reading.guests {
                Text(Self.text(guests))
            } else if !event.attendees.isEmpty {
                Text("^[\(event.attendees.count) attendee](inflect: true)")
            }
            if let text = event.eventDescription, !text.isEmpty {
                Text(verbatim: text).lineLimit(2)
            }
        }
        .textSelection(.enabled)
    }

    /// The old value struck through and the new one, which VoiceOver says in words.
    @ViewBuilder
    private func changed(_ old: String?, to new: String?, font: Font = .body) -> some View {
        let new = new.flatMap { $0.isEmpty ? nil : $0 }
        if old != nil || new != nil {
            VStack(alignment: .leading, spacing: 0) {
                if let old { Text(verbatim: old).strikethrough() }
                if let new { Text(verbatim: new).font(font).strikethrough(isCancelled) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                old.map { Text("Was \($0), now \(new ?? String(localized: "nothing"))") }
                    ?? Text(verbatim: new ?? ""))
        }
    }

    static func word(_ partstat: ICalPartstat) -> String {
        switch partstat {
        case .accepted: String(localized: "accepted")
        case .tentative: String(localized: "maybe")
        case .declined: String(localized: "declined")
        default: String(localized: "no answer")
        }
    }

    /// "4 attendees: 2 accepted, 1 declined, 1 has not answered".
    static func text(_ guests: InvitationReading.Guests) -> String {
        var parts: [String] = []
        if guests.accepted > 0 { parts.append(String(localized: "\(guests.accepted) accepted")) }
        if guests.tentative > 0 { parts.append(String(localized: "\(guests.tentative) maybe")) }
        if guests.declined > 0 { parts.append(String(localized: "\(guests.declined) declined")) }
        if guests.waiting > 0 {
            parts.append(
                guests.waiting == 1
                    ? String(localized: "1 has not answered") : String(localized: "\(guests.waiting) have not answered")
            )
        }
        let answers = parts.formatted(.list(type: .and, width: .narrow))
        return guests.count == 1
            ? String(localized: "1 attendee: \(answers)") : String(localized: "\(guests.count) attendees: \(answers)")
    }
}

// MARK: - Itineraries

/// The message's reservations, one card each — the web's `Itinerary.vue`.
struct ItineraryCards: View {
    let entries: [ItineraryEntry]
    let model: MessageCalendarModel

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            ForEach(entries) { entry in
                if case .unsupported(let type) = entry.kind {
                    Text("Itinerary for \(type) is not supported yet").font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack(alignment: .top, spacing: theme.metrics.spacing.standard) {
                        NCNoteCard(.info) { ItineraryDetails(entry: entry) }
                        if entry.canImport {
                            ImportMenu(
                                calendars: model.eventCalendars,
                                importedInto: model.imported[entry.uid],
                                isBusy: model.busy.contains(entry.uid)
                            ) { calendar in
                                Task { await model.importEntry(entry, into: calendar) }
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct ItineraryDetails: View {
    let entry: ItineraryEntry

    var body: some View {
        HStack(alignment: .top) {
            symbol.view(size: .small, label: .decorative)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.title).font(.headline)
                if let departure = entry.departure, let arrival = entry.arrival {
                    Text(verbatim: "\(departure) → \(arrival)")
                }
                if let start = entry.start {
                    if let end = entry.end {
                        Text((start..<max(end, start)).formatted(.interval.day().month(.abbreviated).hour().minute()))
                    } else {
                        Text(start.formatted(date: .abbreviated, time: .shortened))
                    }
                } else if let day = entry.day {
                    // UTC midnight of the travel day, so read back in UTC.
                    Text(day.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt)))
                }
                if let location = entry.location { Text(verbatim: location).foregroundStyle(.secondary) }
                if let number = entry.reservationNumber {
                    Text("Reservation \(number)").foregroundStyle(.secondary)
                }
            }
        }
        .textSelection(.enabled)
    }

    private var symbol: MailSymbol {
        switch entry.kind {
        case .flight: .flight
        case .train: .train
        case .event, .unsupported: .calendar
        }
    }
}

// MARK: - .ics attachments

/// "Import into calendar" for one calendar attachment — the web's attachment action.
struct CalendarAttachmentImport: View {
    let attachment: AttachmentRecord
    let model: MessageCalendarModel

    @Environment(\.ncTheme) private var theme

    var body: some View {
        HStack(spacing: theme.metrics.spacing.standard) {
            MailSymbol.calendar.view(size: .small, label: .decorative)
            Text(verbatim: attachment.fileName ?? "invite.ics")
            ImportMenu(
                calendars: model.eventCalendars,
                importedInto: model.imported[attachment.attachmentId],
                isBusy: model.busy.contains(attachment.attachmentId)
            ) { calendar in
                Task { await model.importAttachment(attachment, into: calendar) }
            }
        }
    }
}

/// The web's `CalendarImport.vue`: a menu of writable calendars; "Imported into …" once done.
private struct ImportMenu: View {
    let calendars: [CalendarRecord]
    let importedInto: String?
    let isBusy: Bool
    let perform: (CalendarRecord) -> Void

    var body: some View {
        if isBusy {
            ProgressView().controlSize(.small)
        } else {
            Menu {
                ForEach(calendars, id: \.id) { calendar in
                    Button(calendar.displayName ?? calendar.url) { perform(calendar) }
                }
            } label: {
                if let importedInto {
                    Text("Imported into \(importedInto)")
                } else {
                    Text("Import into calendar")
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(calendars.isEmpty)
            .help(calendars.isEmpty ? "No writable calendar" : "Import into calendar")
        }
    }
}
