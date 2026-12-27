// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// The sheet of a meeting proposal: who can when, or the form
/// ([ux-spec.md](../../../docs/product/ux-spec.md#meeting-proposal)).
struct ProposalSheet: View {
    let center: BookingCenter
    @Bindable var model: ProposalFormModel

    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    static let formSize = CGSize(width: 1_040, height: 700)
    static let answersSize = CGSize(width: 780, height: 560)

    var body: some View {
        let size = model.page == .form ? Self.formSize : Self.answersSize
        VStack(spacing: 0) {
            switch model.page {
            case .answers: ProposalAnswers(model: model)
            case .form: ProposalFields(model: model)
            }
            Divider()
            footer.padding(theme.metrics.spacing.comfortable)
        }
        .textFieldStyle(.roundedBorder)
        .frame(width: size.width, height: size.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: title))
        .interactiveDismissDisabled()
    }

    private var title: String {
        model.isNew ? String(localized: "New meeting proposal") : String(localized: "Meeting proposal")
    }

    // MARK: - Footer

    @ViewBuilder
    private var footer: some View {
        switch model.question {
        case .discard:
            BookingQuestionBar(
                title: String(localized: "Discard your changes?"), confirm: String(localized: "Discard"),
                action: { center.discard() }, cancel: cancelQuestion)
        case .delete:
            BookingQuestionBar(
                title: String(localized: "Delete this meeting proposal?"),
                details: String(localized: "\(names) will get an email that it is cancelled."),
                confirm: String(localized: "Delete"), action: { Task { await model.delete() } }, cancel: cancelQuestion)
        case .meeting(let date):
            BookingQuestionBar(
                title: String(localized: "Create a meeting at this time?"),
                details: String(
                    localized:
                        "\(ProposalTimeText(calendar: calendar, locale: locale).full(date.date, minutes: model.draft.duration)). \(names) will be invited, and the proposal ends."
                ),
                confirm: String(localized: "Create Meeting"), isDestructive: false,
                action: { Task { await model.makeMeeting(at: date) } }, cancel: cancelQuestion)
        case nil:
            VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
                BookingStatusLine(
                    failure: model.isGone ? String(localized: "This proposal does not exist any more.") : model.failure,
                    isOffline: model.isOffline, problem: model.page == .form ? model.problem : nil,
                    notice: model.page == .form ? audience : model.notice)
                HStack { buttons }
            }
        }
    }

    @ViewBuilder
    private var buttons: some View {
        if !model.isNew {
            Button("Delete…", role: .destructive) { model.question = .delete }
                .disabled(model.isBusy || model.isOffline || model.isGone)
        }
        if model.isBusy { ProgressView().controlSize(.small) }
        Spacer()
        switch model.page {
        case .answers:
            Button("Edit…") { model.edit() }.disabled(model.isBusy || model.isGone)
            Button("Done") { center.requestClose() }
                .buttonStyle(NCButtonStyle.primary)
                .keyboardShortcut(.cancelAction)
        case .form:
            Button("Cancel", role: .cancel) { center.requestClose() }.keyboardShortcut(.cancelAction)
            Button(model.isNew ? "Send Proposal" : "Update") { Task { await model.save() } }
                .buttonStyle(NCButtonStyle.primary)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!model.canSave)
        }
    }

    private var calendar: Calendar { model.services.clock.calendar }

    private var names: String {
        EventEditorText(calendar: calendar, locale: locale)
            .names(model.draft.participants.map { $0.name ?? $0.address })
    }

    /// Nothing to tell while nothing would be sent.
    private var audience: String? {
        model.canSave ? String(localized: "\(names) will get an email with a link to answer.") : nil
    }

    private func cancelQuestion() { model.question = nil }
}

/// Dates of a proposal in words.
nonisolated struct ProposalTimeText: Sendable {
    let calendar: Calendar
    let locale: Locale

    private var labels: CalendarGridLabels { CalendarGridLabels(calendar: calendar, locale: locale) }

    /// "10:00 – 10:30"
    func times(_ start: Date, minutes: Int) -> String { labels.times(range(start, minutes)) }

    /// With the day.
    func full(_ start: Date, minutes: Int) -> String { labels.spoken(range(start, minutes)) }

    func day(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .weekday(.wide).day().month(.wide).year())
    }

    private func range(_ start: Date, _ minutes: Int) -> CalendarGridRange {
        CalendarGridRange(start: start, end: start.addingTimeInterval(TimeInterval(minutes * 60)), isAllDay: false)
    }

    /// The dates by day, both in their order.
    func days(_ dates: [MeetingProposal.ProposedDate]) -> [(day: Date, dates: [MeetingProposal.ProposedDate])] {
        Dictionary(grouping: dates) { calendar.startOfDay(for: $0.date) }
            .map { ($0.key, $0.value.sorted { $0.date < $1.date }) }
            .sorted { $0.0 < $1.0 }
    }
}
