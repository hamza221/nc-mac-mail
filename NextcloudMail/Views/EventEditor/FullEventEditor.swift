// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// All details of an event, as a sheet.
struct FullEventEditor: View {
    let center: EventEditorCenter
    @Bindable var model: EventEditorModel

    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    static let size = CGSize(width: 820, height: 640)
    private static let trailingWidth: CGFloat = 280

    var body: some View {
        let text = EventEditorText(calendar: model.services.clock.calendar, locale: locale)
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
                    if let conflict = model.conflict {
                        EventConflictView(model: model, conflict: conflict, text: text)
                    } else {
                        EventNotices(model: model)
                        EventTitleField(model: model).font(.title2.weight(.semibold))
                        EventAnswerButtons(model: model)
                        HStack(alignment: .top, spacing: theme.metrics.spacing.loose) {
                            leading(text)
                            trailing(text).frame(width: Self.trailingWidth)
                        }
                    }
                }
                .padding(theme.metrics.spacing.loose)
            }
            Divider()
            VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
                EventStatusBar(model: model, text: text)
                HStack {
                    EventMoreMenu(center: center, model: model, text: text)
                    if model.isBusy { ProgressView().controlSize(.small) }
                    Spacer()
                    // Escape answers the question first, when there is one.
                    if model.question == nil, model.conflict == nil {
                        Button(model.canEdit ? "Cancel" : "Close", role: .cancel) { center.requestClose() }
                            .keyboardShortcut(.cancelAction)
                    }
                    if model.canEdit { EventSaveButton(model: model, text: text) }
                }
            }
            .padding(theme.metrics.spacing.comfortable)
        }
        .textFieldStyle(.roundedBorder)
        .frame(width: Self.size.width, height: Self.size.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.isNew ? Text("New event") : Text("Event"))
        .interactiveDismissDisabled()
    }

    private func leading(_ text: EventEditorText) -> some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
            EventTimeFields(model: model, text: text)
            row("Repeat") { EventRepeatField(model: model, text: text) }
            row("Location") { EventLocationField(model: model) }
            row("Description") { EventNotesField(model: model, minimumHeight: 110) }
            row("Reminders") { EventReminderFields(model: model, text: text) }
            row("Attachments") { EventAttachmentFields(model: model) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func trailing(_ text: EventEditorText) -> some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
            row("Calendar") { EventCalendarField(model: model) }
            row("Status") {
                EventKeywordField(
                    title: String(localized: "Status"), choices: EventEditorText.statuses, value: $model.draft.status
                )
                .disabled(!model.canEdit)
            }
            row("When shared") {
                EventKeywordField(
                    title: String(localized: "When shared"), choices: EventEditorText.visibilities,
                    value: $model.draft.visibility
                )
                .disabled(!model.canEditInvitation)
            }
            row("Show as") {
                EventKeywordField(
                    title: String(localized: "Show as"), choices: EventEditorText.transparencies,
                    value: $model.draft.transparency
                )
                .disabled(!model.canEdit)
            }
            row("Categories") { EventCategoriesField(model: model) }
            row("Color") { EventColorField(model: model) }
            if !model.draft.attendees.isEmpty {
                row("People") { EventPeopleSlot(model: model, text: text) }
            }
        }
        .labelsHidden()
    }

    private func row<Content: View>(
        _ title: String.LocalizationValue, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        EventFieldRow(title: String(localized: title), content: content)
    }
}

/// Puts the sheet of the full editor on a window. Apply it once per window, with its calendar.
struct EventEditorSheet: ViewModifier {
    let shell: CalendarShell
    let view: CalendarViewState

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: isPresented) {
                if let center = shell.eventEditor, let session = center.fullSession(in: view) {
                    FullEventEditor(center: center, model: session.model)
                }
            }
            .alert("This event does not exist any more.", isPresented: isMissing) {
                Button("OK") {}
            } message: {
                Text("It may have been deleted or moved.")
            }
    }

    private var isPresented: Binding<Bool> {
        // It goes only by its own buttons, which ask first.
        Binding(get: { shell.eventEditor?.fullSession(in: view) != nil }, set: { _ in })
    }

    /// Once, on the main window.
    private var isMissing: Binding<Bool> {
        Binding(
            get: { view === shell.view && shell.eventEditor?.isMissing == true },
            set: { if !$0 { shell.eventEditor?.isMissing = false } })
    }
}
