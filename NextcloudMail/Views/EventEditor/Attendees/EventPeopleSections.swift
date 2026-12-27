// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// Everything about people in all details of an event: who, which room, the call, and whether they may pass
/// the invitation on. What the server lacks is not there.
struct EventPeopleSections: View {
    let model: EventEditorModel
    let text: EventEditorText

    @Environment(\.ncTheme) private var theme

    var body: some View {
        if model.canEditInvitation || !model.draft.attendees.isEmpty {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
                HStack {
                    Text("People").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                    Spacer(minLength: 0)
                    EventPeopleMenu(model: model, text: text)
                }
                EventPeopleSlot(model: model, text: text, isDetailed: true)
            }
        }
        if model.canEditInvitation {
            EventRoomsField(model: model, text: text)
            if let group = model.group {
                if group.features.contains(.talk) { EventTalkField(model: model, group: group) }
                if group.features.contains(.invitationForwarding), !model.draft.attendees.isEmpty {
                    EventForwardingField(model: model)
                }
            }
        }
    }
}

/// `X-NC-INVITATION-FORWARDING`, with the web client's two answers.
private struct EventForwardingField: View {
    @Bindable var model: EventEditorModel

    private static let choices: [(value: String, title: String)] = [
        ("TRUE", String(localized: "Anyone")), ("FALSE", String(localized: "Invited people")),
    ]

    var body: some View {
        EventFieldRow(title: String(localized: "Allow forwarding")) {
            EventKeywordField(
                title: String(localized: "Allow forwarding"), choices: Self.choices, value: $model.draft.forwarding
            )
            .help("Choose “Invited people” to keep attendees from forwarding the invitation to others.")
        }
    }
}
