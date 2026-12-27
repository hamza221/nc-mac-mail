// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// The small editor: in a popover on an event, or in the agenda panel.
struct QuickEventEditor: View {
    let center: EventEditorCenter
    let model: EventEditorModel

    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    static let popoverWidth: CGFloat = 340
    private static let maximumHeight: CGFloat = 540

    var body: some View {
        let text = EventEditorText(calendar: model.services.clock.calendar, locale: locale)
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            ScrollView {
                content(text)
                    .padding(.horizontal, theme.metrics.spacing.comfortable)
                    .padding(.top, theme.metrics.spacing.comfortable)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: Self.maximumHeight)
            .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
                EventStatusBar(model: model, text: text)
                if model.conflict == nil { footer(text) }
            }
            .padding([.horizontal, .bottom], theme.metrics.spacing.comfortable)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.isNew ? Text("New event") : Text("Event"))
        .onExitCommand { center.requestClose() }
    }

    @ViewBuilder
    private func content(_ text: EventEditorText) -> some View {
        if let conflict = model.conflict {
            EventConflictView(model: model, conflict: conflict, text: text)
        } else if model.isEditing {
            fields(text)
        } else {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
                EventNotices(model: model)
                EventViewer(facts: EventFacts(model, text: text), text: text)
                if let shell = center.shell, shell.isInMail, let loginId = model.group?.loginId,
                    let objectId = model.opened?.record.id
                {
                    // One view for the stack around it: most events have none of these to show.
                    VStack(alignment: .leading, spacing: 0) {
                        BirthdayContact(objectId: objectId, loginId: loginId, shell: shell)
                        AutoresponderOffer(model: model, loginId: loginId, shell: shell)
                        EventMailSection(objectId: objectId, loginId: loginId, shell: shell)
                    }
                }
                EventAnswerButtons(model: model)
            }
        }
    }

    private func fields(_ text: EventEditorText) -> some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            EventNotices(model: model)
            EventTitleField(model: model)
            EventCalendarField(model: model)
            EventTimeFields(model: model, text: text)
            EventFieldRow(title: String(localized: "Repeat")) { EventRepeatField(model: model, text: text) }
            EventFieldRow(title: String(localized: "Location")) { EventLocationField(model: model) }
            EventFieldRow(title: String(localized: "Description")) { EventNotesField(model: model) }
            if model.canEditInvitation || !model.draft.attendees.isEmpty {
                EventFieldRow(title: String(localized: "People")) { EventPeopleSlot(model: model, text: text) }
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private func footer(_ text: EventEditorText) -> some View {
        HStack(spacing: theme.metrics.spacing.tight) {
            EventMoreMenu(center: center, model: model, text: text)
            Spacer(minLength: 0)
            if model.canEdit || !model.isNew {
                Button("More Details") { center.showAllDetails() }
            }
            if model.isEditing {
                EventSaveButton(model: model, text: text)
            } else if model.canEdit {
                Button("Edit") { model.isEditing = true }
                    .buttonStyle(NCButtonStyle.primary)
            }
        }
        .lineLimit(1)
    }
}
