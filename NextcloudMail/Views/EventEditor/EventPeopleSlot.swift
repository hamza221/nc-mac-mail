// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// **WS-54's place.** The people of an event, in both sizes of the editor.
///
/// It lists who is on the event and edits nobody. `Attendees/` replaces the body and writes
/// ``EventDraft/organizer`` and ``EventDraft/attendees``; saving takes it from there: an organiser is
/// added with the first attendee, and lines nobody touched stay as they are.
struct EventPeopleSlot: View {
    let model: EventEditorModel
    let text: EventEditorText

    var body: some View {
        EventPeopleList(organizer: model.draft.organizerPerson, people: model.draft.people, text: text)
    }
}

/// Who organises the event, and who is invited with their answers.
struct EventPeopleList: View {
    let organizer: CalendarEvent.Person?
    let people: [CalendarEvent.Person]
    let text: EventEditorText

    /// More people than this are a number until asked for.
    private static let shown = 6
    @State private var isShowingAll = false
    @Environment(\.ncTheme) private var theme

    var body: some View {
        if !people.isEmpty {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
                if let organizer {
                    row(organizer.displayName, String(localized: "Organizer"))
                }
                ForEach(Array(guests.prefix(isShowingAll ? guests.count : Self.shown).enumerated()), id: \.offset) {
                    _, person in
                    row(person.displayName, text.answer(person.answer))
                }
                if guests.count > Self.shown, !isShowingAll {
                    Button("Show \(guests.count - Self.shown) More") { isShowingAll = true }.buttonStyle(.link)
                }
            }
        }
    }

    /// Some clients list the organiser as an attendee too.
    private var guests: [CalendarEvent.Person] { people.filter { $0.email == nil || $0.email != organizer?.email } }

    private func row(_ name: String, _ state: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: theme.metrics.spacing.standard)
            Text(verbatim: state).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
