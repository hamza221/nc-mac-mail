// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// The repeat rule in words, and its options under it when asked for.
///
/// They open in place. A popover of the agenda panel would point at the wrong spot
/// (`docs/feedback/library-feedback.md`, WS-51).
struct EventRepeatField: View {
    let model: EventEditorModel
    let text: EventEditorText
    @State var isExpanded = false

    @Environment(\.ncTheme) private var theme

    private var repetition: EventRepeat { model.draft.repetition }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack {
                    Text(verbatim: text.repetition.summary(repetition))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: theme.metrics.spacing.standard)
                    if model.canChangeRepetition {
                        (isExpanded ? MailSymbol.collapse : .expand).view(size: .small, label: .decorative)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.canChangeRepetition)
            .accessibilityLabel(Text("Repeat"))
            .accessibilityValue(Text(verbatim: text.repetition.summary(repetition)))
            .accessibilityHint(isExpanded ? Text("Hides the options") : Text("Shows the options"))
            if model.isOverride {
                note(String(localized: "This date was changed on its own. It cannot repeat."))
            } else if repetition.isIncomplete {
                note(
                    String(
                        localized:
                            "This event repeats in a way that cannot be shown here in full. If you change it, some dates may be lost."
                    ))
            }
            if isExpanded, model.canChangeRepetition { EventRepeatOptions(model: model, text: text.repetition) }
        }
    }

    private func note(_ words: String) -> some View {
        Label {
            Text(verbatim: words).fixedSize(horizontal: false, vertical: true)
        } icon: {
            MailSymbol.warning.view(size: .small, label: .decorative)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct EventRepeatOptions: View {
    let model: EventEditorModel
    let text: EventRepeatText

    @Environment(\.ncTheme) private var theme

    private var options: EventRepeat.Options { model.draft.repetition.options }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Picker("Repeats", selection: frequency) {
                Text("Never").tag(EventRepeat.Frequency.never)
                Text("Daily").tag(EventRepeat.Frequency.daily)
                Text("Weekly").tag(EventRepeat.Frequency.weekly)
                Text("Monthly").tag(EventRepeat.Frequency.monthly)
                Text("Yearly").tag(EventRepeat.Frequency.yearly)
                if options.frequency == .other { Text("In another way").tag(EventRepeat.Frequency.other) }
            }
            if options.frequency != .never, options.frequency != .other {
                EventNumberField(
                    title: every, value: option(\.interval), range: EventRepeat.intervals)
                switch options.frequency {
                case .weekly: weekdays
                case .monthly: days
                case .yearly:
                    months
                    days
                default: EmptyView()
                }
                end
            }
        }
        .padding(theme.metrics.spacing.standard)
        .background(.quinary, in: .rect(cornerRadius: theme.metrics.radius.element))
    }

    private var frequency: Binding<EventRepeat.Frequency> {
        Binding(get: { options.frequency }, set: { model.draft.repetition.setFrequency($0, times: model.draft.times) })
    }

    private func option<Value>(_ path: WritableKeyPath<EventRepeat.Options, Value>) -> Binding<Value> {
        Binding(
            get: { options[keyPath: path] },
            set: { value in model.draft.repetition.change { $0[keyPath: path] = value } })
    }

    private var every: String {
        switch options.frequency {
        case .weekly: String(localized: "Weeks apart")
        case .monthly: String(localized: "Months apart")
        case .yearly: String(localized: "Years apart")
        default: String(localized: "Days apart")
        }
    }

    private var weekdays: some View {
        EventToggleGrid(
            choices: text.week.map { ($0, text.shortName($0), text.name($0)) }, width: 34, chosen: option(\.weekdays))
    }

    private var months: some View {
        EventToggleGrid(
            choices: (1...12).map { ($0, text.shortMonth($0), text.month($0)) }, width: 42, chosen: option(\.months))
    }

    @ViewBuilder
    private var days: some View {
        Picker("On", selection: usesPosition) {
            Text("Days of the month").tag(false)
            Text("A weekday").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel(Text("Which day"))
        if options.position != nil {
            HStack {
                Picker("Which", selection: option(\.position)) {
                    ForEach(EventRepeat.positions, id: \.self) {
                        Text(verbatim: text.ordinal($0)).tag(Optional($0))
                    }
                }
                .labelsHidden()
                Picker("Weekday", selection: positionDays) {
                    ForEach(EventRepeat.positionChoices, id: \.self) { Text(verbatim: text.days($0)).tag($0) }
                }
                .labelsHidden()
            }
        } else {
            EventToggleGrid(
                choices: (1...31).map {
                    ($0, $0.formatted(.number.locale(text.locale)), String(localized: "Day \($0)"))
                },
                width: 28, chosen: option(\.monthDays))
        }
    }

    private var usesPosition: Binding<Bool> {
        Binding(
            get: { options.position != nil },
            set: { model.draft.repetition.setUsesPosition($0, times: model.draft.times) })
    }

    /// The same days in another order are the same choice.
    private var positionDays: Binding<[ICalWeekday]> {
        Binding {
            EventRepeat.positionChoices.first { Set($0) == Set(options.positionDays) } ?? options.positionDays
        } set: { days in
            model.draft.repetition.change { $0.positionDays = days }
        }
    }

    private enum End: Hashable { case never, on, after }

    @ViewBuilder
    private var end: some View {
        Picker("Ends", selection: endKind) {
            Text("Never").tag(End.never)
            Text("On a date").tag(End.on)
            Text("After a number of times").tag(End.after)
        }
        switch options.end {
        case .never: EmptyView()
        case .on(let day):
            DatePicker(
                "Last day",
                selection: Binding(get: { day }, set: { day in model.draft.repetition.change { $0.end = .on(day) } }),
                in: model.draft.times.start..., displayedComponents: .date
            )
            .datePickerStyle(.compact)
            .environment(\.timeZone, .gmt)
        case .after(let count):
            EventNumberField(
                title: String(localized: "Times"),
                value: Binding(
                    get: { count }, set: { count in model.draft.repetition.change { $0.end = .after(count) } }),
                range: EventRepeat.counts)
        }
    }

    private var chosenEnd: End {
        switch options.end {
        case .never: .never
        case .on: .on
        case .after: .after
        }
    }

    private var endKind: Binding<End> {
        Binding {
            chosenEnd
        } set: { kind in
            guard kind != chosenEnd else { return }
            switch kind {
            case .never: model.draft.repetition.change { $0.end = .never }
            case .on: model.draft.repetition.setEndsOnDate(times: model.draft.times)
            // The web client's first suggestion.
            case .after: model.draft.repetition.change { $0.end = .after(2) }
            }
        }
    }
}

/// A number to type or to step through, kept in its range.
struct EventNumberField: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        LabeledContent {
            HStack(spacing: 2) {
                TextField(title, value: checked, format: .number.grouping(.never))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 52)
                    .accessibilityLabel(Text(verbatim: title))
                Stepper(title, value: checked, in: range).labelsHidden()
            }
        } label: {
            Text(verbatim: title)
        }
    }

    private var checked: Binding<Int> {
        Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) })
    }
}

/// Small buttons of which at least one is on. New ones go to the end, as in the web client's rule.
struct EventToggleGrid<Value: Hashable>: View {
    let choices: [(value: Value, title: String, spoken: String)]
    let width: CGFloat
    @Binding var chosen: [Value]

    @Environment(\.ncTheme) private var theme

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: 4)], spacing: 4) {
            ForEach(choices, id: \.value) { choice in
                let isOn = chosen.contains(choice.value)
                Button {
                    if !isOn {
                        chosen.append(choice.value)
                    } else if chosen.count > 1 {
                        chosen.removeAll { $0 == choice.value }
                    }
                } label: {
                    Text(verbatim: choice.title)
                        .font(.caption.weight(isOn ? .bold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 22)
                        .foregroundStyle(isOn ? AnyShapeStyle(theme.colors.onPrimary) : AnyShapeStyle(.primary))
                        .background(
                            isOn ? AnyShapeStyle(theme.colors.primary) : AnyShapeStyle(.quaternary),
                            in: .rect(cornerRadius: theme.metrics.radius.small))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: choice.spoken))
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }
}
