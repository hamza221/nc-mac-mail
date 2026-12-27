// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// Something on the calendar in short, to read. For what the editor does not open: a task, a card, the
/// open message's invitation, and an event whose change waits for a decision.
struct CalendarEventSummary: View {
    let item: CalendarGridItem
    /// Nil for the open message's invitation, which is in no calendar.
    let entry: CalendarEventEntry?
    let calendar: Calendar
    /// The login the calendar belongs to, when there are several.
    let login: String?
    /// Whose mail to look through for messages about it.
    let shell: CalendarShell
    /// False for a task without a date.
    var isDated = true
    var links: [Link] = []
    /// The change of it that waits for the user, and the way to the choice.
    var conflict: (explanation: String, decide: () -> Void)?

    /// A page of another app on the server.
    struct Link: Identifiable {
        let title: String
        let open: @MainActor () -> Void
        var id: String { title }
    }

    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    /// More people than this are a number.
    private static let shownPeople = 6
    private static let width: CGFloat = 300
    private static let descriptionLines = 8

    var body: some View {
        let labels = CalendarGridLabels(calendar: calendar, locale: locale)
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            HStack(alignment: .firstTextBaseline, spacing: theme.metrics.spacing.standard) {
                CalendarEventMarker(item: item)
                Text(labels.title(item))
                    .font(.headline)
                    .strikethrough(item.isStruckThrough)
            }
            if let conflict {
                NCNoteCard(.warning) {
                    HStack {
                        Text(conflict.explanation).fixedSize(horizontal: false, vertical: true)
                        Button("Choose…", action: conflict.decide)
                    }
                }
            }
            VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
                Text(isDated ? labels.spoken(item.range) : String(localized: "No date"))
                if entry?.event.isRecurring == true { Text("Repeats").foregroundStyle(.secondary) }
                ForEach(states(labels), id: \.self) { Text($0).foregroundStyle(.secondary) }
            }
            if let location = item.location { row(String(localized: "Where"), location) }
            if let name = item.calendarName {
                row(
                    entry?.calendar.isDeck == true ? String(localized: "Board") : String(localized: "Calendar"),
                    login.map { "\(name) · \($0)" } ?? name)
            }
            if let labels = entry?.event.details.categories, !labels.isEmpty {
                row(String(localized: "Labels"), labels.formatted(.list(type: .and).locale(locale)))
            }
            if let entry {
                people(entry.event.details)
                if shell.isInMail, !entry.isTask {
                    EventMailSection(objectId: entry.event.objectId, loginId: entry.calendar.loginId, shell: shell)
                }
            }
            if let text = entry?.event.details.description {
                Text(text)
                    .lineLimit(Self.descriptionLines)
                    .textSelection(.enabled)
            }
            if let entry, let limit = entry.limit {
                Text(
                    CalendarSeriesNotice(id: entry.event.objectId, title: labels.title(item), limit: limit).text
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if !links.isEmpty {
                HStack { ForEach(links) { link in Button(link.title, action: link.open) } }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: Self.width, alignment: .leading)
        .padding(theme.metrics.spacing.comfortable)
    }

    /// Everything the drawing says with a shape. The people are listed below by name, and a conflict
    /// has its own note above.
    private func states(_ labels: CalendarGridLabels) -> [String] {
        var item = item
        item.hasAttendees = false
        item.needsDecision = false
        return labels.states(item)
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func people(_ details: CalendarEvent.Details) -> some View {
        if let organizer = details.organizer, !details.attendees.isEmpty {
            row(String(localized: "Organized by"), organizer.displayName)
        }
        if !details.attendees.isEmpty {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
                Text("Attendees").font(.caption).foregroundStyle(.secondary)
                ForEach(Array(details.attendees.prefix(Self.shownPeople).enumerated()), id: \.offset) { _, person in
                    HStack {
                        Text(person.displayName).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: theme.metrics.spacing.standard)
                        Text(Self.answer(person.answer)).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                if details.attendees.count > Self.shownPeople {
                    Text("and \(details.attendees.count - Self.shownPeople) more").foregroundStyle(.secondary)
                }
            }
        }
    }

    private static func answer(_ answer: CalendarEvent.Answer?) -> String {
        switch answer {
        case .accepted: String(localized: "Accepted")
        case .tentative: String(localized: "Maybe")
        case .declined: String(localized: "Declined")
        case .needsAction, nil: String(localized: "No answer")
        }
    }
}
