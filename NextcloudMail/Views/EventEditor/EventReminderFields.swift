// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// The reminders of an event, and a menu of the web client's suggestions for the next one.
struct EventReminderFields: View {
    let model: EventEditorModel
    let text: EventEditorText

    @State private var edited: EventReminder.ID?
    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            ForEach(model.draft.reminders) { reminder in
                EventReminderRow(
                    reminder: binding(reminder), isAllDay: model.draft.times.isAllDay, canEdit: model.canEdit,
                    canBeAbsolute: !model.isRecurring && !model.draft.repetition.isRepeating, start: start,
                    text: text.reminder, isEdited: isEdited(reminder.id)
                ) {
                    model.draft.reminders.removeAll { $0.id == reminder.id }
                }
            }
            if model.canEdit {
                Menu("Add Reminder") {
                    ForEach(model.reminderSuggestions, id: \.self) { seconds in
                        Button(text.reminder.when(model.suggestion(seconds), isAllDay: model.draft.times.isAllDay)) {
                            model.addReminder(seconds: seconds)
                        }
                    }
                }
                .fixedSize()
            }
        }
    }

    private var start: Date {
        model.draft.times.interval(in: model.zones, displayZone: text.calendar.timeZone).start
    }

    private func isEdited(_ id: EventReminder.ID) -> Binding<Bool> {
        Binding(get: { edited == id }, set: { edited = $0 ? id : nil })
    }

    private func binding(_ reminder: EventReminder) -> Binding<EventReminder> {
        Binding {
            model.draft.reminders.first { $0.id == reminder.id } ?? reminder
        } set: { new in
            if let index = model.draft.reminders.firstIndex(where: { $0.id == reminder.id }) {
                model.draft.reminders[index] = new
            }
        }
    }
}

private struct EventReminderRow: View {
    @Binding var reminder: EventReminder
    let isAllDay: Bool
    let canEdit: Bool
    /// A date is the same one for every occurrence, so a series has no use for it.
    let canBeAbsolute: Bool
    let start: Date
    let text: EventReminderText
    @Binding var isEdited: Bool
    let remove: () -> Void

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            HStack(spacing: theme.metrics.spacing.tight) {
                MailSymbol.reminder.view(size: .small, label: .decorative)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: when).fixedSize(horizontal: false, vertical: true)
                    if reminder.isDefault || reminder.action != .display {
                        Text(verbatim: details).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: theme.metrics.spacing.tight)
                if canEdit { menu }
            }
            if isEdited, canEdit, reminder.canEditTime(isAllDay: isAllDay) { fields }
        }
    }

    private var when: String { text.when(reminder, isAllDay: isAllDay) }

    private var details: String {
        [
            reminder.action == .display ? nil : text.kind(reminder.action),
            reminder.isDefault ? String(localized: "The calendar's default") : nil,
        ].compactMap(\.self).joined(separator: " · ")
    }

    private var menu: some View {
        Menu {
            kind(.display)
            kind(.email)
            // The web client offers sound only where an event has it already.
            if reminder.action == .audio { kind(.audio) }
            if case .other = reminder.action { kind(reminder.action) }
            if canBeAbsolute {
                Divider()
                Toggle("Before the Event", isOn: isAbsolute(false))
                Toggle("On a Date", isOn: isAbsolute(true))
            }
            Divider()
            if reminder.canEditTime(isAllDay: isAllDay) {
                Button(isEdited ? "Done" : "Change Time") { isEdited.toggle() }
            }
            Button("Remove", role: .destructive, action: remove)
        } label: {
            MailSymbol.more.view(size: .small, label: .text("Reminder options"))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(Text("Options for the reminder “\(when)”"))
    }

    private func kind(_ action: ICalAlarm.Action) -> some View {
        Toggle(
            text.kind(action), isOn: Binding(get: { reminder.action == action }, set: { _ in reminder.action = action }))
    }

    private func isAbsolute(_ isAbsolute: Bool) -> Binding<Bool> {
        Binding {
            (reminder.date != nil) == isAbsolute
        } set: { _ in
            guard (reminder.date != nil) != isAbsolute else { return }
            if isAbsolute {
                reminder.date = start.addingTimeInterval(TimeInterval(reminder.secondsFromStart ?? 0))
            } else if let date = reminder.date {
                reminder.secondsFromStart = min(Int(date.timeIntervalSince(start)), 0)
            }
            isEdited = true
        }
    }

    @ViewBuilder
    private var fields: some View {
        if let date = reminder.date {
            DatePicker(
                "Remind on", selection: Binding(get: { date }, set: { reminder.date = $0 }),
                displayedComponents: [.date, .hourAndMinute]
            )
            .datePickerStyle(.compact)
            .environment(\.timeZone, text.calendar.timeZone)
        } else if isAllDay {
            let distance = reminder.dayDistance
            HStack {
                amount(distance.amount, { reminder.dayDistance.amount = $0 })
                unit(distance.unit, [.days, .weeks]) { reminder.dayDistance.unit = $0 }
            }
            DatePicker(
                "before at",
                selection: Binding {
                    Date(timeIntervalSince1970: TimeInterval(distance.minutes * 60))
                } set: { time in
                    let minutes = Int(time.timeIntervalSince1970 / 60)
                    reminder.dayDistance.minutes = (minutes % 1_440 + 1_440) % 1_440
                }, displayedComponents: .hourAndMinute
            )
            .environment(\.timeZone, .gmt)
        } else {
            let distance = reminder.distance
            HStack {
                amount(distance.amount, { reminder.distance.amount = $0 })
                unit(distance.unit, EventReminder.Unit.allCases) { reminder.distance.unit = $0 }
                Text("before")
            }
        }
    }

    private func amount(_ value: Int, _ set: @escaping (Int) -> Void) -> some View {
        TextField(
            "Amount",
            value: Binding(
                get: { value },
                set: { set(min(max($0, EventReminder.amounts.lowerBound), EventReminder.amounts.upperBound)) }),
            format: .number.grouping(.never)
        )
        .labelsHidden()
        .multilineTextAlignment(.trailing)
        .frame(width: 52)
    }

    private func unit(
        _ value: EventReminder.Unit, _ units: [EventReminder.Unit], _ set: @escaping (EventReminder.Unit) -> Void
    ) -> some View {
        Picker("Unit", selection: Binding(get: { value }, set: { set($0) })) {
            ForEach(units, id: \.self) { Text(verbatim: text.unit($0)).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
    }
}
