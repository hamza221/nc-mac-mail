// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

extension EventGuest.Status {
    var symbol: MailSymbol {
        switch self {
        case .accepted: .answerYes
        case .tentative: .answerMaybe
        case .declined, .undelivered: .answerNo
        case .delegated: .answerDelegated
        case .waiting, .notInvitedYet: .answerNone
        }
    }
}

extension Attendance {
    var symbol: MailSymbol {
        switch self {
        case .free: .answerYes
        case .tentative: .answerMaybe
        case .busy: .answerNo
        case .away: .absent
        case .unknown, .asking: .unknownTime
        }
    }

    /// Red and green only say again what the sign and the word say.
    func color(_ theme: NCTheme) -> AnyShapeStyle {
        switch self {
        case .free: AnyShapeStyle(theme.colors.success.element)
        case .busy, .away: AnyShapeStyle(theme.colors.error.element)
        case .tentative: AnyShapeStyle(theme.colors.warning.element)
        case .unknown, .asking: AnyShapeStyle(.secondary)
        }
    }
}

extension EventEditorText {
    nonisolated func attendance(_ attendance: Attendance) -> String {
        switch attendance {
        case .free: String(localized: "Free")
        case .tentative: String(localized: "Maybe busy")
        case .busy: String(localized: "Busy")
        case .away: String(localized: "Away")
        case .unknown: String(localized: "Times not known")
        case .asking: String(localized: "Asking…")
        }
    }

    /// "10 – 17 January", in the user's words.
    nonisolated func days(_ absence: PersonAbsence) -> String {
        guard let first = absence.day(absence.firstDay, calendar), let last = absence.day(absence.lastDay, calendar)
        else { return "" }
        let style = Date.IntervalFormatStyle(
            date: .abbreviated, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        // The interval's end is a day too, so it is not the midnight after it.
        return first == last
            ? CalendarGridLabels(calendar: calendar, locale: locale).dayAndMonth(first)
            : (first..<last).formatted(style)
    }
}

/// A sign and a word, in that order everywhere.
struct SignedWord: View {
    let symbol: MailSymbol
    let words: String
    var color = AnyShapeStyle(.secondary)

    var body: some View {
        HStack(spacing: 3) {
            symbol.view(size: .small, label: .decorative).foregroundStyle(color)
            Text(verbatim: words).foregroundStyle(.secondary)
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }
}

/// Somebody on the event, with their answer, whether they can come, and what can be changed about them.
struct GuestRow: View {
    let guest: EventGuest
    let model: EventEditorModel
    let text: EventEditorText
    /// Nil: their time is not asked for.
    var attendance: Attendance?
    var absence: PersonAbsence?
    /// Their clock, where it is known and another one.
    var zone: TimeZone?
    var isDetailed = false

    @Environment(\.ncTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: theme.metrics.spacing.standard) {
            NCAvatar(displayName: guest.displayName, size: .small, label: .decorative)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: guest.displayName).lineLimit(1).truncationMode(.middle)
                if isDetailed, guest.name != nil, let email = guest.email {
                    Text(verbatim: email).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .truncationMode(.middle)
                }
                states
                if let absence { GuestAbsenceLine(absence: absence, text: text) }
            }
            Spacer(minLength: 0)
            if model.canEditInvitation { menu }
        }
        .help(guest.email ?? guest.address)
        .accessibilityElement(children: .contain)
    }

    private var states: some View {
        // Side by side where they fit.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: theme.metrics.spacing.standard) { stateItems }
            VStack(alignment: .leading, spacing: 1) { stateItems }
        }
    }

    @ViewBuilder
    private var stateItems: some View {
        SignedWord(symbol: guest.status.symbol, words: statusWords, color: statusColor)
        if let attendance {
            SignedWord(symbol: attendance.symbol, words: text.attendance(attendance), color: attendance.color(theme))
        }
        if let zone, !model.draft.times.isAllDay {
            SignedWord(symbol: .recentlyContacted, words: localTime(zone))
        }
    }

    private var statusWords: String {
        let status = text.status(guest.status)
        guard let role = guest.role, role != .required else { return status }
        return "\(status) · \(text.role(role))"
    }

    private var statusColor: AnyShapeStyle {
        switch guest.status {
        case .accepted: AnyShapeStyle(theme.colors.success.element)
        case .declined, .undelivered: AnyShapeStyle(theme.colors.error.element)
        case .tentative: AnyShapeStyle(theme.colors.warning.element)
        case .delegated, .waiting, .notInvitedYet: AnyShapeStyle(.secondary)
        }
    }

    private func localTime(_ zone: TimeZone) -> String {
        var calendar = text.calendar
        calendar.timeZone = zone
        return String(
            localized: "\(CalendarGridLabels(calendar: calendar, locale: text.locale).time(model.time.start)) there")
    }

    private var menu: some View {
        Menu {
            if let email = guest.email {
                PersonMenuItems(email: email, title: model.draft.title)
                Divider()
            }
            Picker("Role", selection: Binding(get: { guest.role }, set: { if let role = $0 { set(role) } })) {
                ForEach(EventGuest.Role.allCases, id: \.self) { Text(verbatim: text.role($0)).tag(Optional($0)) }
            }
            .pickerStyle(.inline)
            Toggle(
                "Request a Reply",
                isOn: Binding(get: { guest.wantsReply }, set: { model.draft.setWantsReply($0, of: guest) }))
            Divider()
            Button("Remove", role: .destructive) { model.draft.remove(guest) }
        } label: {
            MailSymbol.more.view(size: .small, label: .text("Options for \(guest.displayName)"))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Email, role, reply, remove")
    }

    private func set(_ role: EventGuest.Role) { model.draft.setRole(role, of: guest) }
}

struct GuestAbsenceLine: View {
    let absence: PersonAbsence
    let text: EventEditorText

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            SignedWord(symbol: .absent, words: String(localized: "Away \(text.days(absence))"))
            if let name = absence.replacementUserDisplayName ?? absence.replacementUserId, !name.isEmpty {
                Text("Replaced by \(name)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .help(absence.message ?? absence.status ?? "")
    }
}

/// A group or team: folded, with its members under it.
struct GuestGroupRow<Member: View>: View {
    let group: EventGuest
    let model: EventEditorModel
    @ViewBuilder let member: (EventGuest) -> Member

    @State private var isOpen = false
    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            HStack(spacing: theme.metrics.spacing.standard) {
                Button {
                    isOpen.toggle()
                } label: {
                    HStack(spacing: theme.metrics.spacing.standard) {
                        MailSymbol.group.view(size: .medium, label: .decorative)
                            .frame(width: theme.metrics.avatar.small)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: group.displayName).lineLimit(1).truncationMode(.middle)
                            HStack(spacing: 3) {
                                (isOpen ? MailSymbol.collapse : .expand).view(size: .small, label: .decorative)
                                Text(verbatim: AttendeeSuggestions.count(group.members.count))
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(group.members.isEmpty)
                .accessibilityElement(children: .combine)
                .accessibilityHint(isOpen ? Text("Hides the members") : Text("Shows the members"))
                Spacer(minLength: 0)
                if model.canEditInvitation {
                    Button {
                        model.draft.remove(group)
                    } label: {
                        MailSymbol.remove.view(size: .small, label: .text("Remove \(group.displayName)"))
                    }
                    .buttonStyle(.borderless)
                    .help("Remove the group and its members")
                }
            }
            if isOpen {
                VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
                    ForEach(group.members) { member($0) }
                }
                .padding(.leading, theme.metrics.spacing.comfortable)
            }
        }
    }
}
