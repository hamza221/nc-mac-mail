// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailSync
import NextcloudUI
import SwiftUI

/// What the web client can choose as well: time zone, appearance, tasks and editing. Every control
/// writes through ``CalendarShell/change(_:)`` and reads back what every calendar surface reads.
struct CalendarPreferenceSections: View {
    let shell: CalendarShell
    /// Whose Files the folder is chosen from. Nil: nobody is signed in.
    let filesSession: String?

    @State private var isChoosingFolder = false
    @Environment(\.locale) private var locale

    var body: some View {
        Section {
            CalendarZonePicker(clock: shell.clock) { zone in shell.change { $0.timeZone = zone } }
            Toggle(
                "Show the calendar beside mail",
                isOn: Binding(get: { shell.showsCalendarInMail }, set: { shell.setShowsCalendarInMail($0) }))
        } header: {
            Text("General")
        }

        Section {
            Toggle("Weekends", isOn: binding(\.display.showsWeekends))
            Toggle("Week numbers", isOn: binding(\.display.showsWeekNumbers))
            Toggle("Limit the number of events shown in month view", isOn: binding(\.display.limitsEvents))
            Toggle("Declined events", isOn: binding(\.display.events.showsDeclined))
            Picker("Density in day and week view", selection: binding(\.display.density)) {
                ForEach(CalendarGridConfiguration.Density.allCases, id: \.self) { density in
                    Text(verbatim: CalendarSettingsText.length(density.minutes, locale: locale)).tag(density)
                }
            }
        } header: {
            Text("Appearance")
        }

        Section {
            Toggle("Tasks in the calendar", isOn: binding(\.display.events.showsTasks))
            if shell.display.events.showsTasks {
                Toggle("Completed tasks", isOn: binding(\.display.events.showsCompletedTasks))
            }
        } header: {
            Text("Tasks")
        }

        Section {
            if let editor = shell.eventEditor {
                Toggle(
                    isOn: Binding(get: { !editor.skipsQuickEditor }, set: { editor.setSkipsQuickEditor(!$0) })
                ) {
                    Text("Simple event editor")
                    Text("“More Details” opens the detailed one.")
                }
            }
            reminder("Default reminder", isAllDay: false, binding(\.reminder))
            reminder("Default reminder for all-day events", isAllDay: true, binding(\.allDayReminder))
            LabeledContent("Attachments folder") {
                HStack {
                    Text(verbatim: shell.preferences.attachmentsFolder)
                        .lineLimit(1).truncationMode(.middle)
                    Button("Choose…") { isChoosingFolder = true }
                        .disabled(filesSession == nil)
                        .accessibilityLabel(Text("Choose the attachments folder"))
                }
            }
        } header: {
            Text("Editing")
        } footer: {
            if shell.webLogins.isEmpty {
                Text("Kept on this Mac.")
            } else {
                Text(
                    "These choices are also saved for Nextcloud Calendar in the browser. Changes made there do not appear here."
                )
            }
        }
        .sheet(isPresented: $isChoosingFolder) {
            if let filesSession {
                FilesPicker(sessionId: filesSession, mode: .folder) { choice in
                    guard case .folder(let path) = choice else { return }
                    shell.change { $0.attachmentsFolder = FilesPath.normalize(path) }
                }
            }
        }
    }

    private func binding<Value>(_ path: WritableKeyPath<CalendarPreferences, Value>) -> Binding<Value> {
        Binding(get: { shell.preferences[keyPath: path] }, set: { new in shell.change { $0[keyPath: path] = new } })
    }

    /// The web client's suggestions. One that was chosen elsewhere, or before, stays among them.
    private func reminder(
        _ title: LocalizedStringKey, isAllDay: Bool, _ selection: Binding<Int?>
    ) -> some View {
        let text = EventReminderText(calendar: shell.clock.calendar, locale: locale)
        var choices = EventAlarm.suggestions(isAllDay: isAllDay)
        if let chosen = selection.wrappedValue, !choices.contains(chosen) { choices.append(chosen) }
        return Picker(title, selection: selection) {
            Text("None").tag(Int?.none)
            ForEach(choices, id: \.self) { seconds in
                Text(verbatim: text.when(EventAlarm(id: 0, seconds: seconds), isAllDay: isAllDay)).tag(Int?(seconds))
            }
        }
    }
}

enum CalendarSettingsText {
    /// "15 minutes", "1 hour".
    static func length(_ minutes: Int, locale: Locale) -> String {
        let unit: Set<Duration.UnitsFormatStyle.Unit> = minutes < 60 ? [.minutes] : [.hours]
        return Duration.seconds(minutes * 60).formatted(.units(allowed: unit, width: .wide).locale(locale))
    }
}

/// The zone the calendar is shown in: the Mac's, or one of the system's.
struct CalendarZonePicker: View {
    let clock: CalendarClock
    let choose: (TimeZone?) -> Void

    var body: some View {
        LabeledContent("Time zone") {
            Menu {
                Toggle(automatic, isOn: Binding(get: { clock.fixedZone == nil }, set: { _ in choose(nil) }))
                if let zone = clock.fixedZone {
                    Toggle(Self.name(zone), isOn: Binding(get: { true }, set: { _ in choose(zone) }))
                }
                Divider()
                TimeZoneRegionMenus { choose(TimeZone(identifier: $0)) }
            } label: {
                Text(verbatim: current)
            }
            .fixedSize()
            .accessibilityLabel(Text("Time zone"))
            .accessibilityValue(Text(verbatim: current))
        }
    }

    private var automatic: String { String(localized: "Automatic (\(Self.name(clock.systemTimeZone)))") }
    private var current: String { clock.fixedZone.map(Self.name) ?? automatic }

    private static func name(_ zone: TimeZone) -> String { zone.identifier.replacingOccurrences(of: "_", with: " ") }
}

/// What only this Mac does: reminders, and quiet during meetings.
struct CalendarAlertSection: View {
    @Bindable var settings: CalendarAlertSettings

    @Environment(\.locale) private var locale

    var body: some View {
        Section {
            Toggle("Show event reminders", isOn: $settings.showsReminders)
            Picker("Snooze for", selection: $settings.snoozeMinutes) {
                ForEach(CalendarAlertSettings.snoozeChoices, id: \.self) { minutes in
                    Text(verbatim: CalendarSettingsText.length(minutes, locale: locale)).tag(minutes)
                }
            }
            .disabled(!settings.showsReminders)
            Toggle(isOn: $settings.isQuietDuringMeetings) {
                Text("Hold back new-mail banners during meetings")
                Text("They arrive as one summary when the meeting ends.")
            }
        } header: {
            Text("Reminders on this Mac")
        }
    }
}
