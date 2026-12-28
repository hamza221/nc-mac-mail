// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import NextcloudUI
import SwiftUI

/// "Create task" — the web's `TaskModal.vue`: a VTODO in one of the login's task lists.
struct TaskSheet: View {
    let message: MessageViewModel
    let calendar: MessageCalendarModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme
    @State private var draft = TaskDraft(title: "", note: "")
    @State private var calendarId: Int64?
    @State private var hasStart = false
    @State private var hasDue = false
    @State private var start = Date()
    @State private var due = Date()
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if calendar.taskCalendars.isEmpty {
                ContentUnavailableView {
                    Label {
                        Text("No task lists")
                    } icon: {
                        MailSymbol.task.view(size: .large, label: .decorative)
                    }
                } description: {
                    Text("Create a calendar with tasks in Nextcloud Calendar or Tasks to add tasks from mail.")
                }
            } else {
                Form {
                    TextField("Title", text: $draft.title)
                    CalendarPicker(title: "Task list", calendars: calendar.taskCalendars, selection: $calendarId)
                    Toggle("All day", isOn: $draft.isAllDay)
                    Toggle("Start", isOn: $hasStart)
                    if hasStart {
                        DatePicker("Start", selection: $start, displayedComponents: components).labelsHidden()
                    }
                    Toggle("Due", isOn: $hasDue)
                    if hasDue {
                        DatePicker("Due", selection: $due, displayedComponents: components).labelsHidden()
                    }
                    Section("Note") {
                        TextEditor(text: $draft.note).frame(minHeight: 100)
                    }
                }
                .formStyle(.grouped)
                .environment(\.timeZone, calendar.timeZone)
            }
            if let failure = calendar.failure {
                Text(failure).font(.caption).foregroundStyle(theme.colors.error.element).padding(.horizontal)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || target == nil || draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding()
        }
        .frame(minWidth: 440, minHeight: 440)
        .task {
            guard let header = message.header else { return }
            draft = TaskDraft.initial(subject: header.subject, preview: message.bodyText)
            calendarId = calendar.taskCalendars.first?.id
        }
    }

    private var components: DatePickerComponents { draft.isAllDay ? [.date] : [.date, .hourAndMinute] }

    private var target: CalendarRecord? {
        calendar.taskCalendars.first { $0.id == calendarId }
    }

    private func save() {
        guard let target else { return }
        var task = draft
        task.start = hasStart ? start : nil
        task.due = hasDue ? due : nil
        saving = true
        Task {
            if await calendar.create(task: task, in: target) {
                dismiss()
            }
            saving = false
        }
    }
}
