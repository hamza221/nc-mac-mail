// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI

/// The shape every sheet here has: a title, the content, and the buttons at the bottom.
struct CalendarManagementFrame<Content: View, Buttons: View>: View {
    let title: String
    var width: CGFloat = 440
    @ViewBuilder let content: () -> Content
    @ViewBuilder let buttons: () -> Buttons

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
            Text(verbatim: title).font(.headline).lineLimit(2).accessibilityAddTraits(.isHeader)
            content()
            HStack(spacing: theme.metrics.spacing.standard) { buttons() }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A line that says something did not work.
struct CalendarFailureLine: View {
    let text: String

    var body: some View {
        Label {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            MailSymbol.warning.view(size: .small, label: .decorative)
        }
        .font(.callout)
        .onAppear { AccessibilityNotification.Announcement(text).post() }
        .onChange(of: text) { _, new in AccessibilityNotification.Announcement(new).post() }
    }
}

/// Which account, where there are several.
struct CalendarLoginPicker: View {
    let logins: [CalendarLogin]
    @Binding var selection: String

    var body: some View {
        if logins.count > 1 {
            EventFieldRow(title: String(localized: "Account")) {
                Picker("Account", selection: $selection) {
                    ForEach(logins) { Text(verbatim: "\($0.loginName) · \($0.host)").tag($0.id) }
                }
                .labelsHidden()
            }
        }
    }
}

/// A new calendar, or everything that can be changed about one.
struct CalendarFormSheet: View {
    @State private var model: CalendarFormModel

    @FocusState private var isNameFocused: Bool
    @Environment(\.calendar) private var calendar
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    init(model: CalendarFormModel) { _model = State(initialValue: model) }

    var body: some View {
        CalendarManagementFrame(title: title) {
            if let name = model.changesFor {
                Text("This is \(name)’s calendar. What you change here changes for \(name) too.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            EventFieldRow(title: String(localized: "Name")) {
                TextField("Name", text: $model.name, prompt: Text("Calendar name"))
                    .textFieldStyle(.roundedBorder).labelsHidden().focused($isNameFocused)
            }
            EventFieldRow(title: String(localized: "Color")) { CalendarColorField(model: model) }
            if model.record == nil {
                CalendarLoginPicker(logins: model.logins, selection: $model.loginId)
                VStack(alignment: .leading, spacing: 0) {
                    Toggle("Also holds tasks", isOn: $model.holdsTasks)
                    Text("This cannot be changed later.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if model.canBeTransparent || model.canBeMuted {
                VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
                    if model.canBeTransparent { Toggle("Never show me as busy", isOn: $model.isTransparent) }
                    if model.canBeMuted { Toggle("Mute reminders", isOn: $model.isMuted) }
                }
            }
            if model.hasReminders { reminders }
            if model.hasFailed {
                CalendarFailureLine(text: String(localized: "It could not be saved. Try again later."))
            }
        } buttons: {
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button(model.record == nil ? "Create" : "Save") {
                Task { if await model.save() { dismiss() } }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canSave)
        }
        .onAppear { isNameFocused = true }
    }

    private var title: String {
        model.info.map { String(localized: "Edit “\($0.name)”") } ?? String(localized: "New Calendar")
    }

    private var reminders: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            picker(String(localized: "Default reminder"), isAllDay: false, $model.reminder)
            picker(String(localized: "Default reminder for all-day events"), isAllDay: true, $model.allDayReminder)
            Text("New events in this calendar get these reminders.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func picker(
        _ title: String, isAllDay: Bool, _ selection: Binding<CalendarFormModel.Reminder>
    ) -> some View {
        EventFieldRow(title: title) {
            Picker(title, selection: selection) {
                ForEach(CalendarFormModel.choices(isAllDay: isAllDay, including: selection.wrappedValue), id: \.self) {
                    Text(verbatim: words($0, isAllDay: isAllDay)).tag($0)
                }
            }
            .labelsHidden()
        }
    }

    private func words(_ reminder: CalendarFormModel.Reminder, isAllDay: Bool) -> String {
        switch reminder {
        case .none: String(localized: "None")
        case .seconds(let seconds):
            EventReminderText(calendar: calendar, locale: locale)
                .when(EventAlarm(id: 0, seconds: seconds), isAllDay: isAllDay)
        }
    }
}

/// Colours to pick from, and the system's panel for any other.
private struct CalendarColorField: View {
    let model: CalendarFormModel

    @Environment(\.ncTheme) private var theme

    private static let size: CGFloat = 20
    private static let columns = [GridItem(.adaptive(minimum: size))]

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: theme.metrics.spacing.standard) {
                if !Self.palette.contains(where: { $0.color == model.color }) {
                    swatch(model.color, title: String(localized: "Current color"))
                }
                ForEach(Self.palette, id: \.title) { swatch($0.color, title: $0.title) }
            }
            ColorPicker("Other color", selection: other, supportsOpacity: false).font(.callout)
        }
    }

    private static let palette: [(color: NCRGB, title: String)] = EventEditorText.colors.compactMap { color in
        CSSColorNames.color(color.name).map { ($0, color.title) }
    }

    private func swatch(_ color: NCRGB, title: String) -> some View {
        let isSelected = model.color == color
        return Button {
            model.pick(color)
        } label: {
            Circle().fill(color.color).frame(width: Self.size, height: Self.size)
                .overlay {
                    if isSelected {
                        MailSymbol.checkmark.view(size: .small, label: .decorative)
                            .foregroundStyle(NCContrast.preferredForeground(on: color).color)
                    }
                }
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var other: Binding<Color> {
        Binding {
            model.color.color
        } set: { color in
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            model.pick(NCRGB(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent))
        }
    }
}

/// Reads the calendar before it can be edited.
struct CalendarEditSheet: View {
    let id: CalendarInfo.ID
    let center: CalendarManagementCenter

    @State private var model: CalendarFormModel?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let model {
            CalendarFormSheet(model: model)
        } else {
            ProgressView().controlSize(.small).padding().task {
                guard let login = center.find(id)?.login, let store = center.shell?.store,
                    let record = try? await store.calendar(id: id)
                else { return dismiss() }
                model = CalendarFormModel(record, sessionId: login.id, center: center)
            }
        }
    }
}
