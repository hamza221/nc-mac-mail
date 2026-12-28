// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// The form of a proposal: what and who, and beside it the calendar to pick times in.
struct ProposalFields: View {
    @Bindable var model: ProposalFormModel

    @FocusState private var isTitleFocused: Bool
    @State private var typed = Date.distantPast
    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    private static let width: CGFloat = 340

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                fields.padding(theme.metrics.spacing.loose)
            }
            .frame(width: Self.width)
            Divider()
            ProposalTimesGrid(model: model)
        }
        .disabled(model.isOffline || model.isBusy || model.isGone)
        .onAppear {
            isTitleFocused = model.isNew
            typed = nextHour
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
                Text(model.isNew ? "New meeting proposal" : "Meeting proposal").font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if let account = model.account.title { Text(verbatim: account).foregroundStyle(.secondary) }
            }
            row("Title") {
                TextField("Title", text: $model.draft.title, prompt: Text("What it is about"))
                    .labelsHidden().accessibilityLabel(Text("Title"))
                    .focused($isTitleFocused)
            }
            row("Description") { BookingNotesField(text: optional(\.description)) }
            VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
                row("Location") {
                    TextField(
                        "Location", text: model.makesConversation ? .constant("") : optional(\.location),
                        prompt: model.makesConversation ? Text("A Talk conversation") : Text("Add a location")
                    )
                    .labelsHidden()
                    .disabled(model.makesConversation)
                }
                // Where Talk is gone, a proposal that asks for it can still be changed to a place.
                if model.hasConversations || model.makesConversation {
                    Toggle("Add a Talk conversation", isOn: $model.makesConversation).toggleStyle(.checkbox)
                }
            }
            row("Duration") {
                BookingMinutesField(
                    title: String(localized: "Duration"), minutes: $model.minutes, choices: [15, 30, 45, 60, 90, 120],
                    text: BookingText(calendar: model.services.clock.calendar, locale: locale))
            }
            Toggle("Notify me when people answer", isOn: $model.draft.responseNotify).toggleStyle(.checkbox)
            row("People") { ProposalPeople(model: model, text: eventText) }
            row("Times") { times }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row<Content: View>(
        _ title: String.LocalizationValue, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        EventFieldRow(title: String(localized: title), content: content)
    }

    private func optional(_ field: WritableKeyPath<MeetingProposal, String?>) -> Binding<String> {
        Binding(get: { model.draft[keyPath: field] ?? "" }, set: { model.draft[keyPath: field] = $0 })
    }

    // MARK: - Times

    private var times: some View {
        let calendar = model.services.clock.calendar
        let text = ProposalTimeText(calendar: calendar, locale: locale)
        return VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            ForEach(model.draft.dates, id: \.date) { date in
                let name = text.full(date.date, minutes: model.draft.duration)
                VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
                    HStack {
                        Button {
                            model.grid.show(model.services.clock.day(of: date.date))
                            model.grid.selection = .item(ProposalTimesGrid.id(date.date))
                        } label: {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(verbatim: text.day(date.date))
                                Text(verbatim: text.times(date.date, minutes: model.draft.duration))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Show in the calendar")
                        .accessibilityLabel(Text(verbatim: name))
                        Spacer(minLength: 0)
                        Button {
                            model.removeTime(date.date)
                        } label: {
                            MailSymbol.remove.view(size: .small, label: .text("Remove \(name)"))
                        }
                        .buttonStyle(.borderless)
                        .help("Remove this time")
                    }
                    suits(date.date)
                }
                .padding(.bottom, theme.metrics.spacing.tight)
            }
            HStack {
                DatePicker("Another time", selection: $typed, displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .datePickerStyle(.compact)
                    .environment(\.calendar, calendar)
                    .environment(\.timeZone, calendar.timeZone)
                    .fixedSize()
                Button("Add") { model.addTime(typed) }
                    .accessibilityLabel(Text("Add this time"))
            }
            Text(verbatim: hint).font(.caption)
                .foregroundStyle(
                    model.timeProblem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.colors.error.element)
                )
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var eventText: EventEditorText {
        EventEditorText(calendar: model.services.clock.calendar, locale: locale)
    }

    /// Whether everybody can come then, as far as that was asked.
    @ViewBuilder
    private func suits(_ date: Date) -> some View {
        if let people = model.attendance(at: date) {
            AttendanceLines(people: people, isOffline: model.isOffline, text: eventText).font(.caption)
        } else if !model.draft.participants.isEmpty {
            Text("Show it in the calendar to see who is free.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var hint: String {
        switch model.timeProblem {
        case .isOver: String(localized: "That time is over.")
        case .isWholeDay: String(localized: "Pick a time of day, not a whole day.")
        case nil: String(localized: "Or drag in the calendar.")
        }
    }

    private var nextHour: Date {
        let clock = model.services.clock
        return clock.calendar.nextDate(
            after: clock.now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? clock.now
    }
}
