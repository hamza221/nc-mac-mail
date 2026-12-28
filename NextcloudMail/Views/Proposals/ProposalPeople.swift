// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// Who is asked, and whether they have to be there.
struct ProposalPeople: View {
    let model: ProposalFormModel
    let text: EventEditorText

    @State private var attendeeText = ""
    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            AttendeeField(
                text: $attendeeText, services: model.services, login: model.login, invited: model.invited,
                onAdd: model.invite)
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
                state(of: person)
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

    /// For all the days in the calendar beside it, where somebody who is free has nothing to see.
    private func state(of person: MeetingProposal.Participant) -> some View {
        let attendance = model.times.attendance(of: person.address, at: model.shownInterval)
        return SignedWord(symbol: attendance.symbol, words: words(attendance), color: attendance.color(theme))
    }

    private func words(_ attendance: Attendance) -> String {
        switch attendance {
        case .free:
            model.grid.mode == .day
                ? String(localized: "Free on the day shown") : String(localized: "Free on the days shown")
        case .busy: String(localized: "Busy at times")
        case .tentative: String(localized: "Maybe busy at times")
        case .away: String(localized: "Away at times")
        case .unknown, .asking: text.attendance(attendance)
        }
    }
}
