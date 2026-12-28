// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailSync
import NextcloudUI
import SwiftUI

/// The people of an event, in both sizes of the editor: who is invited, and whether the time suits them.
struct EventPeopleSlot: View {
    let model: EventEditorModel
    let text: EventEditorText
    /// All details: with addresses, and the sheet to find a time in.
    let isDetailed: Bool

    @State private var times: AttendeeTimes
    @State private var isFindingTime = false
    @State private var isShowingAll = false
    @Environment(\.ncTheme) private var theme

    /// More people than this are a number until asked for.
    private static let shown = 6

    init(model: EventEditorModel, text: EventEditorText, isDetailed: Bool = false) {
        self.model = model
        self.text = text
        self.isDetailed = isDetailed
        _times = State(initialValue: AttendeeTimes(services: model.services))
    }

    var body: some View {
        if model.canEditInvitation {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
                if model.canInvite { AttendeeField(model: model) } else { noAddress }
                if !guests.isEmpty {
                    // Before the people, who may be more than there is room for.
                    if model.canInvite {
                        AttendeeTimesSummary(model: model, times: times, text: text)
                        if isDetailed {
                            Button("Find a Time…") { isFindingTime = true }
                        }
                    }
                    list
                }
            }
            .task(id: query) {
                guard let query else { return }
                // Dragging the date picker along passes many weeks.
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                await times.follow(query, ownTimes: model.savedTimes, wantsDetails: true)
            }
            .sheet(isPresented: $isFindingTime) { FindTimeSheet(model: model, text: text) }
        } else {
            EventPeopleList(
                organizer: model.draft.organizerPerson, people: model.draft.people, title: model.draft.title, text: text
            )
        }
    }

    /// Some clients list the organiser as an attendee too.
    private var guests: [EventGuest] {
        let organizer = model.organizer?.email.lowercased()
        return model.draft.guests.filter { $0.email == nil || $0.email != organizer }
    }

    /// Nil while there is nobody to ask about.
    private var query: AttendeeTimesQuery? {
        guard model.canInvite, !guests.isEmpty else { return nil }
        return model.timesQuery(for: model.peopleToAsk, around: model.time)
    }

    private var noAddress: some View {
        Text(
            verbatim: model.calendar?.isDelegated == true
                ? String(
                    localized:
                        "Whoever this calendar belongs to has no email address, so nobody can be invited from it.")
                : String(localized: "To invite people, add your email address in your Nextcloud settings.")
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - The list

    private var list: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            if let organizer = model.organizer {
                OrganizerRow(
                    organizer: organizer, model: model, text: text,
                    attendance: times.attendance(of: organizer.email, at: model.time))
            }
            ForEach(guests.prefix(isShowingAll ? guests.count : Self.shown)) { guest in
                if guest.kind == .group {
                    GuestGroupRow(group: guest, model: model) { row($0) }
                } else {
                    row(guest)
                }
            }
            if guests.count > Self.shown, !isShowingAll {
                Button("Show \(guests.count - Self.shown) More") { isShowingAll = true }.buttonStyle(.link)
            }
        }
    }

    private func row(_ guest: EventGuest) -> some View {
        let details = guest.email.flatMap { times.details[$0] }
        let zone = details?.timeZone.flatMap(TimeZone.init(identifier:))
        return GuestRow(
            guest: guest, model: model, text: text,
            attendance: times.attendance(of: guest.email ?? guest.address, at: model.time),
            absence: guest.email.flatMap {
                times.absence(of: $0, at: model.time, calendar: model.services.clock.calendar)
            },
            zone: zone.flatMap { zone in
                let start = model.time.start
                return zone.secondsFromGMT(for: start) == text.calendar.timeZone.secondsFromGMT(for: start) ? nil : zone
            }, isDetailed: isDetailed)
    }
}

/// Who invites, and where the user may choose, who else could.
private struct OrganizerRow: View {
    let organizer: EventOrganizer
    let model: EventEditorModel
    let text: EventEditorText
    let attendance: Attendance

    @State private var owner: FoundPrincipal?
    @Environment(\.ncTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: theme.metrics.spacing.standard) {
            NCAvatar(displayName: organizer.displayName, size: .small, label: .decorative)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: organizer.displayName).lineLimit(1).truncationMode(.middle)
                HStack(spacing: theme.metrics.spacing.standard) {
                    Text("Organizer").font(.caption).foregroundStyle(.secondary)
                    SignedWord(
                        symbol: attendance.symbol, words: text.attendance(attendance), color: attendance.color(theme))
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if let other { menu(other) }
        }
        .help(organizer.email)
        .task(id: ownerPath) {
            owner = nil
            guard let path = ownerPath, let sessionId = model.group?.sessionId else { return }
            await model.services.scheduling(sessionId)?.requestPrincipal(path: path)
            await model.followAnswer(.principal, path, as: FoundPrincipal.self) { owner = $0.value }
        }
    }

    /// Only in a calendar somebody shared: the server sends invitations for its owner and for the user. In a
    /// delegated one it sends for the owner alone.
    private var ownerPath: String? { model.calendar?.owner }

    private var other: EventOrganizer? {
        guard ownerPath != nil else { return nil }
        let owner = owner.flatMap { owner in owner.email.map { EventOrganizer(email: $0, name: owner.name) } }
        return [model.defaultOrganizer, owner].compactMap(\.self).first {
            $0.email.caseInsensitiveCompare(organizer.email) != .orderedSame
        }
    }

    private func menu(_ other: EventOrganizer) -> some View {
        Menu {
            Button("Make \(other.displayName) the Organizer") { model.draft.setOrganizer(other, attending: nil) }
            Button("Make \(other.displayName) the Organizer and Attend") {
                model.draft.setOrganizer(other, attending: organizer)
            }
        } label: {
            MailSymbol.more.view(size: .small, label: .text("Choose the organizer"))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Choose the organizer")
    }
}

/// Email and copy, beside the caption of the people.
struct EventPeopleMenu: View {
    let model: EventEditorModel
    let text: EventEditorText

    var body: some View {
        let addresses = model.draft.allGuests.filter { !$0.isBooking && $0.kind != .group }.compactMap(\.email)
        if !addresses.isEmpty {
            Menu {
                if let mail = Self.mail(to: addresses, about: model.draft.title) {
                    Button("Email Attendees…") { SystemEvents.shared.post(.compose(mailto: mail)) }
                }
                Button("Copy Attendees") {
                    NSPasteboard.general.copy(model.draft.guestTable(text))
                    model.say(String(localized: "Attendees copied"))
                }
            } label: {
                MailSymbol.more.view(size: .small, label: .text("Actions for all attendees"))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Email or copy the attendees")
        }
    }

    static func mail(to addresses: [String], about title: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = addresses.joined(separator: ",")
        if !title.isEmpty { parts.queryItems = [URLQueryItem(name: "subject", value: title)] }
        return parts.url
    }
}

/// Email and copy for one of the people, in the menu of their row.
struct PersonMenuItems: View {
    let email: String
    /// The event's, for the subject.
    let title: String

    var body: some View {
        if let mail = EventPeopleMenu.mail(to: [email], about: title) {
            Button("Email…") { SystemEvents.shared.post(.compose(mailto: mail)) }
        }
        Button("Copy Address") { NSPasteboard.general.copy(email) }
    }
}

/// Who organises the event, and who is invited with their answers.
struct EventPeopleList: View {
    let organizer: CalendarEvent.Person?
    let people: [CalendarEvent.Person]
    /// The event's.
    let title: String
    let text: EventEditorText

    /// More people than this are a number until asked for.
    private static let shown = 6
    @State private var isShowingAll = false
    @Environment(\.ncTheme) private var theme

    var body: some View {
        if !people.isEmpty {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
                if let organizer {
                    row(organizer, String(localized: "Organizer"))
                }
                ForEach(Array(guests.prefix(isShowingAll ? guests.count : Self.shown).enumerated()), id: \.offset) {
                    _, person in
                    row(person, text.answer(person.answer))
                }
                if guests.count > Self.shown, !isShowingAll {
                    Button("Show \(guests.count - Self.shown) More") { isShowingAll = true }.buttonStyle(.link)
                }
            }
        }
    }

    /// Some clients list the organiser as an attendee too.
    private var guests: [CalendarEvent.Person] { people.filter { $0.email == nil || $0.email != organizer?.email } }

    private func row(_ person: CalendarEvent.Person, _ state: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: person.displayName).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: theme.metrics.spacing.standard)
            Text(verbatim: state).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .help(person.email ?? "")
        .contextMenu { if let email = person.email { PersonMenuItems(email: email, title: title) } }
    }
}
