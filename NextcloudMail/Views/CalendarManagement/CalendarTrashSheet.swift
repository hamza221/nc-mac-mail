// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailSync
import NextcloudUI
import SwiftUI

/// What was deleted from a login's calendars, and the way back.
struct CalendarTrashSheet: View {
    @State private var model: CalendarTrashModel
    /// The zone the calendar shows.
    let calendar: Calendar

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    private static let listHeight: CGFloat = 300

    init(model: CalendarTrashModel, calendar: Calendar) {
        _model = State(initialValue: model)
        self.calendar = calendar
    }

    var body: some View {
        CalendarManagementFrame(title: String(localized: "Trash Bin"), width: 560) {
            CalendarLoginPicker(logins: model.logins, selection: $model.loginId)
            content.frame(height: Self.listHeight).frame(maxWidth: .infinity)
            if case .failed(let text) = model.phase, model.lines != nil { CalendarFailureLine(text: text) }
            notes
        } buttons: {
            if model.lines?.isEmpty == false {
                Button("Empty Trash Bin…", role: .destructive) { model.askToEmpty() }.disabled(!model.canEmpty)
            }
            if model.phase == .asking || !model.busy.isEmpty { ProgressView().controlSize(.small) }
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .task(id: model.loginId) { await model.show() }
        .alert(
            questionTitle,
            isPresented: Binding(get: { model.question != nil }, set: { if !$0 { model.question = nil } }),
            presenting: model.question
        ) { question in
            Button(question.button, role: .destructive) { Task { await model.confirm(question) } }
            Button("Cancel", role: .cancel) {}
        } message: { question in
            Text(verbatim: question.message)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let lines = model.lines {
            if lines.isEmpty {
                empty(
                    model.isOff
                        ? String(localized: "This server keeps nothing that was deleted.")
                        : String(localized: "The trash bin is empty."))
            } else {
                List(lines) { row($0) }.listStyle(.bordered)
            }
        } else if case .failed(let text) = model.phase {
            empty(text)
        } else {
            ProgressView("Asking your server…").frame(maxHeight: .infinity)
        }
    }

    private func empty(_ text: String) -> some View {
        VStack(spacing: theme.metrics.spacing.standard) {
            MailSymbol.trash.view(size: .large, label: .decorative)
            Text(verbatim: text).multilineTextAlignment(.center)
        }
        .frame(maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func row(_ line: CalendarTrashModel.Line) -> some View {
        HStack(spacing: theme.metrics.spacing.standard) {
            EventSwatch.image(color(line)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: line.title).lineLimit(1).truncationMode(.middle)
                Text(verbatim: detail(line)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: theme.metrics.spacing.standard)
            if model.busy.contains(line.id) {
                ProgressView().controlSize(.small)
            } else if line.canChange {
                Button("Restore") { Task { await model.restore(line) } }
                    .accessibilityLabel(Text("Restore \(line.title)"))
                Button("Delete…", role: .destructive) { model.question = .delete(line) }
                    .accessibilityLabel(Text("Delete \(line.title) for good"))
            }
        }
        .disabled(model.isOffline)
        .padding(.vertical, theme.metrics.spacing.hairline)
    }

    private func color(_ line: CalendarTrashModel.Line) -> NCRGB {
        line.item.color.flatMap(CalendarInfo.color) ?? line.calendar?.color ?? NCUsernameColor.rgb(for: line.title)
    }

    /// "Personal · 14 Jan 2027 at 10:00 · Deleted yesterday".
    private func detail(_ line: CalendarTrashModel.Line) -> String {
        var parts = [line.item.kind == .calendar ? String(localized: "Calendar") : line.calendar?.name].compactMap(
            \.self)
        if let start = line.item.start {
            // An all-day event has a date and no time zone.
            let zone = line.item.isAllDay ? TimeZone.gmt : calendar.timeZone
            parts.append(
                start.formatted(
                    Date.FormatStyle(
                        date: .abbreviated, time: line.item.isAllDay ? .omitted : .shortened, locale: locale,
                        calendar: calendar, timeZone: zone)))
        }
        if let deleted = line.item.deletedAt {
            let when = deleted.formatted(
                Date.RelativeFormatStyle(presentation: .named, locale: locale, calendar: calendar))
            parts.append(String(localized: "Deleted \(when)"))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var notes: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
            if model.isOffline {
                Text("You are offline. This is the last list your server gave, and it cannot be changed now.")
            }
            if let days = model.retentionDays, days > 0 {
                Text(
                    days == 1
                        ? String(localized: "Your server deletes what is in here for good after 1 day.")
                        : String(localized: "Your server deletes what is in here for good after \(days) days."))
            }
            if model.hasReadOnly {
                Text("What came from a calendar you can only read cannot be restored or deleted by you.")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var questionTitle: String { model.question?.title ?? "" }
}

extension CalendarTrashModel.Question {
    var title: String {
        switch self {
        case .delete(let line): String(localized: "Delete “\(line.title)” for good?")
        case .empty: String(localized: "Empty the trash bin?")
        }
    }

    var button: String {
        switch self {
        case .delete: String(localized: "Delete")
        case .empty: String(localized: "Empty Trash Bin")
        }
    }

    var message: String {
        switch self {
        case .delete(let line) where line.item.kind == .calendar:
            String(
                localized:
                    "The calendar and everything in it are lost, for you and for everybody it was shared with. This cannot be undone."
            )
        case .delete: String(localized: "Nobody can bring it back after this.")
        case .empty(let count):
            count == 1
                ? String(
                    localized:
                        "1 item is lost for good, for you and for everybody it was shared with. This cannot be undone.")
                : String(
                    localized:
                        "\(count) items are lost for good, for you and for everybody they were shared with. This cannot be undone."
                )
        }
    }
}
