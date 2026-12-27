// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// Save, or what an update can be for.
struct EventSaveButton: View {
    let model: EventEditorModel
    let text: EventEditorText

    var body: some View {
        let scopes = model.scopes
        Group {
            if model.isNew {
                button(String(localized: "Save"), .occurrence)
            } else if scopes.count > 1 {
                Menu("Update") {
                    ForEach(scopes, id: \.self) { scope in
                        Button(text.update(scope, isRecurring: true)) { model.run { await $0.save(scope) } }
                    }
                }
                .menuStyle(.button)
                .buttonStyle(.borderedProminent)
                .fixedSize()
            } else {
                let scope = scopes.first ?? .occurrence
                button(text.update(scope, isRecurring: model.isRecurring), scope)
            }
        }
        .disabled(!model.canSave || model.question != nil || model.conflict != nil)
        // The menu has the key for everybody to see; here it works inside a sheet or a popover.
        .background {
            Button("") { model.saveOrAsk() }
                .keyboardShortcut(.return, modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private func button(_ title: String, _ scope: ICalScope) -> some View {
        Button(title) { model.run { await $0.save(scope) } }
            .buttonStyle(NCButtonStyle.primary)
    }
}

/// Everything else that can be done with an event.
struct EventMoreMenu: View {
    let center: EventEditorCenter
    let model: EventEditorModel
    let text: EventEditorText

    var body: some View {
        Menu {
            if let link = model.messageLink {
                Button("Show Message") {
                    if center.requestClose() { SystemEvents.shared.post(link) }
                }
                Divider()
            }
            if !model.isNew {
                if let link = model.link {
                    Button("Copy Link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link.absoluteString, forType: .string)
                        model.say(String(localized: "Link copied"))
                    }
                }
                Button("Export…") { EventExport.run(model) }
                Button("Duplicate") { center.duplicate() }
                ForEach(model.deletionScopes, id: \.self) { scope in
                    Button(text.delete(scope, isRecurring: model.isRecurring), role: .destructive) {
                        model.askToDelete(scope)
                    }
                }
                Divider()
            }
            Toggle(
                "Always Open All Details",
                isOn: Binding(get: { center.skipsQuickEditor }, set: { center.setSkipsQuickEditor($0) }))
        } label: {
            MailSymbol.more.view(size: .small, label: .text("More actions"))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More actions")
        .disabled(model.isBusy)
    }
}

/// Saving an event as an `.ics` file.
enum EventExport {
    static func run(_ model: EventEditorModel) {
        guard let file = model.export else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.name
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try file.data.write(to: url, options: .atomic)
        } catch {
            model.say(String(localized: "The file could not be written."))
        }
    }
}

/// An attendee's answer.
struct EventAnswerButtons: View {
    let model: EventEditorModel

    var body: some View {
        if let own = model.ownAttendee, !model.isCancelled {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    button(String(localized: "Accept"), .accepted, isChosen: own.answer == .accepted)
                    button(String(localized: "Maybe"), .tentative, isChosen: own.answer == .tentative)
                    button(String(localized: "Decline"), .declined, isChosen: own.answer == .declined)
                }
                .disabled(model.hasChanges || model.isBusy)
                if model.hasChanges {
                    Text("Save your changes before you answer.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func button(_ title: String, _ answer: ICalPartstat, isChosen: Bool) -> some View {
        Button {
            model.run { await $0.answer(answer) }
        } label: {
            HStack(spacing: 4) {
                if isChosen { MailSymbol.checkmark.view(size: .small, label: .decorative) }
                Text(verbatim: title)
            }
        }
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// What the user has to know before they type.
struct EventNotices: View {
    let model: EventEditorModel

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            if model.isCancelled {
                note(.warning, String(localized: "This event was cancelled."))
            }
            if !model.canEdit {
                note(.info, String(localized: "You can only read this calendar."))
            } else if model.isSomebodyElses {
                note(.info, String(localized: "Changes are not sent to the organizer."))
            }
        }
    }

    private func note(_ symbol: MailSymbol, _ words: String) -> some View {
        Label {
            Text(verbatim: words).fixedSize(horizontal: false, vertical: true)
        } icon: {
            symbol.view(size: .small, label: .decorative)
        }
        .foregroundStyle(.secondary)
    }
}

/// Above the buttons: a question, what went wrong, or who will hear of the change.
struct EventStatusBar: View {
    let model: EventEditorModel
    let text: EventEditorText

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            if let failure = model.failure {
                Label {
                    Text(verbatim: failure).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    MailSymbol.warning.view(size: .small, label: .decorative)
                }
                .foregroundStyle(theme.colors.error.element)
            }
            if let question = model.question {
                EventQuestionBar(model: model, question: question, text: text)
            } else if model.isEditing, let audience = model.audience {
                Text(verbatim: text.told(audience.people, isAskedAgain: audience.isAskedAgain))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let notice = model.notice {
                Text(verbatim: notice).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EventQuestionBar: View {
    let model: EventEditorModel
    let question: EventEditorModel.Question
    let text: EventEditorText

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text(verbatim: title).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
            if let details {
                Text(verbatim: details).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            // Side by side where they fit, which three buttons in a panel do not.
            ViewThatFits(in: .horizontal) {
                HStack { buttons }
                VStack(alignment: .leading) { buttons }
            }
        }
        .padding(theme.metrics.spacing.standard)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quinary, in: .rect(cornerRadius: theme.metrics.radius.element))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: title))
        .onAppear { AccessibilityNotification.Announcement(title).post() }
    }

    private var title: String {
        switch question {
        case .discard: String(localized: "Discard your changes?")
        case .scope: String(localized: "Which dates do you want to update?")
        case .seriesTime: String(localized: "The series keeps its time.")
        case .access(let files, _):
            files.count == 1
                ? String(localized: "These people need access to “\(files[0])”")
                : String(localized: "These people need access to \(files.count) files")
        case .delete(let scope):
            switch scope {
            case .occurrence where model.isRecurring: String(localized: "Delete this date?")
            case .occurrence: String(localized: "Delete this event?")
            case .future: String(localized: "Delete this and all future dates?")
            case .series: String(localized: "Delete the entire series?")
            }
        }
    }

    private var details: String? {
        switch question {
        case .discard, .scope: return nil
        case .seriesTime:
            return String(
                localized:
                    "A new time for the entire series can only be set on its first date. Your other changes are saved for all dates."
            )
        case .access(_, let people):
            return String(
                localized: "\(text.names(people)). Sharing makes a link that opens the file for anybody who has it.")
        case .delete:
            let people = model.deletionAudience
            guard !people.isEmpty else { return nil }
            return model.isSomebodyElses
                ? String(localized: "\(text.names(people.map(\.displayName))) will be told that you decline.")
                : String(localized: "\(text.names(people.map(\.displayName))) will get an email.")
        }
    }

    @ViewBuilder
    private var buttons: some View {
        switch question {
        case .discard:
            destructive(String(localized: "Discard")) { model.discard() }
            cancel(String(localized: "Go On Editing"))
        case .scope:
            ForEach(model.scopes, id: \.self) { scope in
                Button(text.update(scope, isRecurring: true)) { model.run { await $0.save(scope) } }
            }
            cancel(String(localized: "Cancel"))
        case .seriesTime:
            Button("Save Without the New Time") { model.run { await $0.agreeToSeriesTime() } }
            cancel(String(localized: "Cancel"))
        case .access:
            Button("Share and Save") { model.run { await $0.answerAccess(share: true) } }
                .disabled(!model.canAttach)
            Button("Save Without Sharing") { model.run { await $0.answerAccess(share: false) } }
            cancel(String(localized: "Cancel"))
        case .delete(let scope):
            destructive(String(localized: "Delete")) { model.run { await $0.delete(scope) } }
            cancel(String(localized: "Cancel"))
        }
    }

    private func destructive(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, role: .destructive, action: action).tint(theme.colors.error.element)
    }

    private func cancel(_ title: String) -> some View {
        Button(title, role: .cancel) { model.goOn() }.keyboardShortcut(.cancelAction)
    }
}

/// Two versions of the event beside each other.
struct EventConflictView: View {
    let model: EventEditorModel
    let conflict: EventConflict
    let text: EventEditorText

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
            Label {
                Text(verbatim: conflict.title).font(.headline).fixedSize(horizontal: false, vertical: true)
            } icon: {
                MailSymbol.warning.view(size: .medium, label: .decorative)
            }
            let differences = conflict.differences(text)
            if !differences.isEmpty {
                Grid(
                    alignment: .topLeading, horizontalSpacing: theme.metrics.spacing.comfortable,
                    verticalSpacing: theme.metrics.spacing.standard
                ) {
                    GridRow {
                        Text("Yours").font(.caption).foregroundStyle(.secondary)
                        Text("In the calendar").font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityHidden(true)
                    ForEach(differences) { difference in
                        Divider()
                        Text(verbatim: difference.label).font(.caption).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        GridRow {
                            Text(verbatim: difference.mine)
                                .accessibilityLabel(Text("\(difference.label), yours: \(difference.mine)"))
                            Text(verbatim: difference.theirs)
                                .accessibilityLabel(
                                    Text("\(difference.label), in the calendar: \(difference.theirs)"))
                        }
                        .lineLimit(6)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else if let title = (conflict.mine ?? conflict.theirs)?.title {
                Text(verbatim: title)
            }
            ViewThatFits(in: .horizontal) {
                HStack { buttons }
                VStack(alignment: .leading) { buttons }
            }
            .disabled(model.isBusy)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var buttons: some View {
        Button(conflict.keepMineTitle) { model.run { await $0.keepMine() } }
        Button(conflict.useTheirsTitle) { model.run { await $0.useTheirs() } }
        if conflict.kind == .changed || conflict.kind == .deleted {
            Button("Go On Editing", role: .cancel) { model.goOn() }.keyboardShortcut(.cancelAction)
        }
    }
}
