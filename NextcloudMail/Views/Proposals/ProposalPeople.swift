// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// Who is asked, and whether they have to be there.
struct ProposalPeople: View {
    let model: ProposalFormModel

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            ProposalPeopleField(model: model)
            ForEach(model.draft.participants, id: \.address) { row($0) }
        }
    }

    private func row(_ person: MeetingProposal.Participant) -> some View {
        let name = ProposalAnswersTable.name(person)
        let canChange = ProposalFormModel.canSetAttendance(of: person)
        return HStack(spacing: theme.metrics.spacing.standard) {
            NCAvatar(displayName: name, user: person.address, size: .small, label: .decorative)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                if name != person.address {
                    Text(verbatim: person.address).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            Picker(
                "Attendance of \(name)",
                selection: Binding(get: { person.attendance }, set: { model.setAttendance($0, of: person) })
            ) {
                Text("Required").tag(MeetingProposal.Participant.Attendance.required)
                Text("Optional").tag(MeetingProposal.Participant.Attendance.optional)
            }
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .disabled(!canChange)
            .help(canChange ? "" : String(localized: "To change this, remove \(name) and add them again."))
            Button {
                model.remove(person)
            } label: {
                MailSymbol.remove.view(size: .small, label: .text("Remove \(name)"))
            }
            .buttonStyle(.borderless)
            .help("Remove from the proposal")
        }
    }
}

/// **WS-54's place.** Finds people. This is the composer's field, without its chips: who was added is
/// listed under it. Whatever takes its place calls ``ProposalFormModel/add(_:)-(\[EventSeed.Person\])``.
struct ProposalPeopleField: View {
    let model: ProposalFormModel

    @Environment(\.ncTheme) private var theme

    var body: some View {
        RecipientField(
            label: String(localized: "Invite"), addresses: [], provider: model.suggestions, isInternal: nil,
            onAdd: { addresses in
                let people = addresses.filter(\.isValid).map { EventSeed.Person(email: $0.email, name: $0.label) }
                Task { await model.add(people) }
            }, onRemove: { _ in }
        )
        .padding(theme.metrics.spacing.tight)
        .background(.quinary, in: .rect(cornerRadius: theme.metrics.radius.small))
    }
}
