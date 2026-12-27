// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// What is proposed, and who can when.
struct ProposalAnswers: View {
    let model: ProposalFormModel

    @Environment(\.ncTheme) private var theme

    private var proposal: MeetingProposal { model.draft }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
                Text(verbatim: proposal.title.isEmpty ? String(localized: "Untitled proposal") : proposal.title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if let account = model.account.title { Text(verbatim: account).foregroundStyle(.secondary) }
                if let notes = proposal.description, !notes.isEmpty {
                    Text(EventEditorText.linked(notes)).lineLimit(4).textSelection(.enabled)
                }
                if let location { fact(.domain, location) }
                fact(.recentlyContacted, model.text.length(proposal.duration * 60))
                fact(
                    .contacts,
                    String(localized: "\(proposal.answered) of \(proposal.participants.count) people answered"))
            }
            if proposal.dates.isEmpty || proposal.participants.isEmpty {
                Text("There are no times or no people in it.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProposalAnswersTable(
                    proposal: proposal, calendar: model.services.clock.calendar,
                    isEnabled: !model.isBusy && !model.isOffline && !model.isGone && model.question == nil
                ) { model.question = .meeting($0) }
            }
        }
        .padding([.horizontal, .top], theme.metrics.spacing.loose)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var location: String? {
        guard let location = proposal.location, !location.isEmpty else { return nil }
        return model.makesConversation ? String(localized: "A Talk conversation, made with the meeting") : location
    }

    private func fact(_ symbol: MailSymbol, _ text: String) -> some View {
        Label {
            Text(verbatim: text)
        } icon: {
            symbol.view(size: .small, label: .decorative)
        }
        .foregroundStyle(.secondary)
    }
}

/// The times in rows, by day, the people in columns.
struct ProposalAnswersTable: View {
    let proposal: MeetingProposal
    let calendar: Calendar
    let isEnabled: Bool
    let choose: (MeetingProposal.ProposedDate) -> Void

    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    private static let personWidth: CGFloat = 92

    var body: some View {
        let text = ProposalTimeText(calendar: calendar, locale: locale)
        let answers = Self.answers(proposal)
        ScrollView([.horizontal, .vertical]) {
            Grid(
                alignment: .leading, horizontalSpacing: theme.metrics.spacing.standard,
                verticalSpacing: theme.metrics.spacing.standard
            ) {
                GridRow {
                    // The button before the people, so that it is there however many they are.
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    ForEach(proposal.participants, id: \.address) { head($0) }
                }
                .accessibilityHidden(true)
                ForEach(text.days(proposal.dates), id: \.day) { day in
                    Text(verbatim: text.day(day.day))
                        .font(.callout.weight(.semibold))
                        .padding(.top, theme.metrics.spacing.tight)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(day.dates, id: \.date) { date in
                        GridRow {
                            Text(verbatim: text.times(date.date, minutes: proposal.duration)).monospacedDigit()
                                .fixedSize()
                                .accessibilityLabel(
                                    Text(verbatim: text.full(date.date, minutes: proposal.duration)))
                            Button("Create Meeting…") { choose(date) }
                                .controlSize(.small)
                                .fixedSize()
                                .disabled(!isEnabled)
                                .accessibilityLabel(
                                    Text(
                                        "Create meeting on \(text.full(date.date, minutes: proposal.duration))"))
                            ForEach(proposal.participants, id: \.address) { person in
                                cell(person, answers[Self.key(person.id, date.id)])
                            }
                        }
                    }
                }
            }
            .padding(.bottom, theme.metrics.spacing.standard)
        }
        .defaultScrollAnchor(.topLeading)
        .accessibilityLabel(Text("Answers"))
    }

    private func head(_ person: MeetingProposal.Participant) -> some View {
        VStack(spacing: theme.metrics.spacing.hairline) {
            NCAvatar(displayName: Self.name(person), user: person.address, size: .medium, label: .decorative)
            Text(verbatim: Self.name(person)).font(.caption).lineLimit(1).truncationMode(.middle)
            if person.attendance == .optional {
                Text("optional").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(width: Self.personWidth)
        .help(person.address)
        .gridCellAnchor(.top)
    }

    private func cell(_ person: MeetingProposal.Participant, _ answer: MeetingProposal.Vote.Answer?) -> some View {
        let (symbol, word) = Self.look(answer)
        return VStack(spacing: 0) {
            symbol.view(size: .small, label: .decorative)
                .foregroundStyle(color(answer))
            Text(verbatim: word).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(width: Self.personWidth)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(Self.name(person)): \(word)"))
    }

    private func color(_ answer: MeetingProposal.Vote.Answer?) -> AnyShapeStyle {
        switch answer {
        case .yes: AnyShapeStyle(theme.colors.success.element)
        case .no: AnyShapeStyle(theme.colors.error.element)
        case .maybe: AnyShapeStyle(theme.colors.warning.element)
        case nil: AnyShapeStyle(.secondary)
        }
    }

    // MARK: - Reading

    static func name(_ person: MeetingProposal.Participant) -> String {
        person.name.flatMap { $0.isEmpty ? nil : $0 } ?? person.address
    }

    static func look(_ answer: MeetingProposal.Vote.Answer?) -> (MailSymbol, String) {
        switch answer {
        case .yes: (.checkmark, String(localized: "Yes"))
        case .no: (.remove, String(localized: "No"))
        case .maybe: (.eventTentative, String(localized: "Maybe"))
        case nil: (.noAnswer, String(localized: "No answer"))
        }
    }

    struct Key: Hashable {
        let person: Int
        let date: Int
    }

    static func key(_ person: Int?, _ date: Int?) -> Key? {
        guard let person, let date else { return nil }
        return Key(person: person, date: date)
    }

    static func answers(_ proposal: MeetingProposal) -> [Key?: MeetingProposal.Vote.Answer] {
        Dictionary(proposal.votes.map { (Key(person: $0.participant, date: $0.date), $0.vote) }) { _, last in last }
    }
}
