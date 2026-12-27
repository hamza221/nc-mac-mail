// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// What a sheet asks before it does something, in the sheet itself.
nonisolated enum BookingQuestion: Hashable, Sendable {
    case discard
    case delete
    /// Make the meeting at this date.
    case meeting(MeetingProposal.ProposedDate)
}

/// Something open in the one sheet of ``BookingCenter``.
@MainActor
protocol BookingForm: AnyObject {
    var id: UUID { get }
    var hasChanges: Bool { get }
    var question: BookingQuestion? { get set }
}

/// A question with its buttons, at the foot of a sheet.
struct BookingQuestionBar: View {
    let title: String
    var details: String?
    let confirm: String
    var isDestructive = true
    let action: () -> Void
    let cancel: () -> Void

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text(verbatim: title).fontWeight(.semibold)
            if let details { Text(verbatim: details).font(.callout) }
            HStack {
                if isDestructive {
                    Button(confirm, role: .destructive, action: action).tint(theme.colors.error.element)
                } else {
                    Button(confirm, action: action)
                }
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(theme.metrics.spacing.standard)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quinary, in: .rect(cornerRadius: theme.metrics.radius.element))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: title))
        .onAppear { AccessibilityNotification.Announcement(title).post() }
    }
}

/// One line above the buttons of a sheet: what went wrong, else why nothing can be saved, else what
/// saving does.
struct BookingStatusLine: View {
    var failure: String?
    var isOffline = false
    var problem: String?
    var notice: String?

    @Environment(\.ncTheme) private var theme

    var body: some View {
        Group {
            if let failure {
                line(failure, .warning).foregroundStyle(theme.colors.error.element)
                    .onAppear { AccessibilityNotification.Announcement(failure).post() }
            } else if isOffline {
                line(BookingText.offline, .warning)
            } else if let text = problem ?? notice {
                Text(verbatim: text).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func line(_ text: String, _ symbol: MailSymbol) -> some View {
        Label {
            Text(verbatim: text)
        } icon: {
            symbol.view(size: .small, label: .decorative)
        }
    }
}

/// The text field of these forms for more than one line.
struct BookingNotesField: View {
    @Binding var text: String

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.ncTheme) private var theme

    var body: some View {
        TextEditor(text: $text)
            .font(.body)
            // The other fields fade by themselves.
            .foregroundStyle(isEnabled ? .primary : .tertiary)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 56, maxHeight: 160)
            .fixedSize(horizontal: false, vertical: true)
            .padding(theme.metrics.spacing.tight)
            .background(.quinary, in: .rect(cornerRadius: theme.metrics.radius.small))
            .accessibilityLabel(Text("Description"))
    }
}

/// Minutes, typed or from a list.
struct BookingMinutesField: View {
    let title: String
    @Binding var minutes: String
    let choices: [Int]
    let text: BookingText

    @Environment(\.ncTheme) private var theme

    var body: some View {
        HStack(spacing: theme.metrics.spacing.tight) {
            TextField(title, text: $minutes)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 56)
                .accessibilityLabel(Text("\(title) in minutes"))
            Text("minutes").foregroundStyle(.secondary).accessibilityHidden(true)
            Menu {
                ForEach(choices, id: \.self) { choice in
                    Button(text.length(choice * 60)) { minutes = String(choice) }
                }
            } label: {
                MailSymbol.expand.view(size: .small, label: .text("Usual lengths"))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }
}
