// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import NextcloudUI
import SwiftUI

/// Something that came from outside and waits for the user's yes: a calendar file or a subscription.
nonisolated enum CalendarIntake: Hashable, Codable, Sendable {
    struct File: Hashable, Codable, Sendable {
        var url: URL
        /// A copy the Share extension left, deleted once it was read.
        var isTemporary: Bool
        /// Whose menu it was chosen from.
        var calendarId: Int64?
    }

    case file(File)
    /// The link as it was clicked.
    case subscription(URL)

    static func file(_ url: URL, isTemporary: Bool) -> CalendarIntake {
        .file(File(url: url, isTemporary: isTemporary))
    }
}

/// The window for one ``CalendarIntake``. Opening the same file or link again brings it forward.
struct CalendarIntakeScene: Scene {
    static let id = "calendar-intake"

    let session: AppSession

    var body: some Scene {
        WindowGroup(id: Self.id, for: CalendarIntake.self) { $intake in
            if let intake {
                CalendarIntakeWindow(intake: intake, shell: session.calendar, store: session.store)
                    .environment(session)
                    .ncTheme(session.theme)
            }
        }
        .windowResizability(.contentSize)
        .handlesExternalEvents(matching: [])
        // The access to the file ends with the launch it was opened in.
        .restorationBehavior(.disabled)
    }
}

struct CalendarIntakeWindow: View {
    let intake: CalendarIntake
    let shell: CalendarShell
    let store: MailStore

    var body: some View {
        switch intake {
        case .file(let file): CalendarImportView(model: CalendarImportModel(file, shell: shell, store: store))
        case .subscription(let url):
            CalendarSubscribeView(model: CalendarSubscribeModel(url, shell: shell, store: store))
        }
    }
}

// MARK: - Importing

struct CalendarImportView: View {
    @State private var model: CalendarImportModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme
    @Environment(AppSession.self) private var session

    private static let size = CGSize(width: 520, height: 420)

    init(model: CalendarImportModel) { _model = State(initialValue: model) }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
            Text(model.fileName).font(.headline).lineLimit(1).truncationMode(.middle)
            switch model.phase {
            case .reading:
                ProgressView("Reading the file…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let failure):
                message(.warning, failure.message)
            case .choosing, .importing:
                if model.targets.isEmpty, session.calendar.catalog.isLoaded {
                    message(.warning, String(localized: "There is no calendar you can add events to."))
                } else {
                    targetPicker
                    list
                    guests
                }
            case .finished(let imported, let failed):
                message(failed == 0 ? .checkmark : .warning, Self.result(imported: imported, failed: failed))
            }
            buttons
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: Self.size.width, height: Self.size.height)
        .navigationTitle("Import Events")
        .task { await model.load() }
        .onChange(of: session.calendar.catalog.logins) { Task { await model.calendarsChanged() } }
        .onDisappear { model.stop() }
    }

    private var isImporting: Bool {
        if case .importing = model.phase { true } else { false }
    }

    private var targetPicker: some View {
        let titles = CalendarListSections.titles(of: session.calendar.catalog.logins)
        return Picker(
            "Import into",
            selection: Binding {
                model.target?.id
            } set: { id in
                Task { await model.choose(model.targets.first { $0.id == id }) }
            }
        ) {
            ForEach(model.targets, id: \.id) { calendar in
                let name = CalendarInfo(calendar)?.name ?? ""
                Text(titles.count > 1 ? "\(name) · \(titles[calendar.loginId] ?? "")" : name).tag(calendar.id)
            }
        }
        .disabled(isImporting)
    }

    private var list: some View {
        List(model.items) { row($0) }
            .listStyle(.bordered)
            .disabled(isImporting)
    }

    private func row(_ item: CalendarFile.Item) -> some View {
        Toggle(
            isOn: Binding {
                model.selected.contains(item.id)
            } set: {
                model.select(item, $0)
            }
        ) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.title).lineLimit(2)
                    Spacer(minLength: theme.metrics.spacing.standard)
                    Text(when(item)).foregroundStyle(.secondary).layoutPriority(1)
                }
                if let note = note(item) { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .toggleStyle(.checkbox)
        .disabled(!model.fits(item))
    }

    private func when(_ item: CalendarFile.Item) -> String {
        guard let start = item.start else { return String(localized: "No date") }
        let calendar = session.calendar.clock.calendar
        let style = Date.FormatStyle(
            date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone
        ).weekday(.abbreviated).day().month(.abbreviated).year()
        return start.formatted(item.isAllDay ? style : style.hour().minute())
    }

    private func note(_ item: CalendarFile.Item) -> String? {
        var notes: [String] = []
        if item.isRecurring { notes.append(String(localized: "Repeats")) }
        if item.isTask { notes.append(String(localized: "Task")) }
        if !model.fits(item) {
            notes.append(
                item.isTask
                    ? String(localized: "This calendar does not take tasks.")
                    : String(localized: "This calendar does not take events."))
        } else {
            switch model.known[item.id] {
            case .here: notes.append(String(localized: "Already in this calendar. Importing replaces it."))
            case .elsewhere(let name):
                notes.append(String(localized: "Already in “\(name)”. Importing adds a second copy."))
            case nil: break
            }
        }
        return notes.isEmpty ? nil : notes.joined(separator: " · ")
    }

    @ViewBuilder
    private var guests: some View {
        let count = model.selectedWithGuests
        if count > 0 {
            Label {
                Text(
                    count == 1
                        ? String(localized: "1 of these events has attendees. Your server may send them invitations.")
                        : String(
                            localized: "\(count) of these events have attendees. Your server may send them invitations."
                        ))
            } icon: {
                MailSymbol.eventAttendees.view(size: .small, label: .decorative)
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var buttons: some View {
        HStack {
            switch model.phase {
            case .choosing where !model.targets.isEmpty:
                Text("\(model.selected.count) of \(model.items.count) selected").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import \(model.selected.count)") { model.start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.selected.isEmpty)
            case .importing(let done):
                ProgressView(value: Double(done), total: Double(max(model.selected.count, 1))) {
                    Text("Importing \(done) of \(model.selected.count)")
                }
                Button("Stop") { model.stop() }.keyboardShortcut(.cancelAction)
            default:
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func message(_ symbol: MailSymbol, _ text: String) -> some View {
        CalendarIntakeMessage(symbol: symbol, text: text)
    }

    static func result(imported: Int, failed: Int) -> String {
        let done =
            imported == 1
            ? String(localized: "1 event imported.") : String(localized: "\(imported) events imported.")
        let sent = String(localized: "The server gets them as soon as this Mac is online.")
        guard failed > 0 else { return imported == 0 ? done : "\(done) \(sent)" }
        return "\(done) "
            + (failed == 1
                ? String(localized: "1 could not be imported.")
                : String(localized: "\(failed) could not be imported."))
    }
}

private struct CalendarIntakeMessage: View {
    let symbol: MailSymbol
    let text: String

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(spacing: theme.metrics.spacing.standard) {
            symbol.view(size: .large, label: .decorative)
            Text(text).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Subscribing

struct CalendarSubscribeView: View {
    @State private var model: CalendarSubscribeModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme

    @Environment(AppSession.self) private var session

    private static let width: CGFloat = 460

    init(model: CalendarSubscribeModel) { _model = State(initialValue: model) }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
            switch model.phase {
            case .done:
                CalendarIntakeMessage(
                    symbol: .checkmark,
                    text: String(localized: "Subscribed. The events appear once your server has read the calendar."))
            default:
                Text("Subscribe to this calendar?").font(.headline)
                Form {
                    LabeledContent("Address") {
                        Text(model.address).lineLimit(3).truncationMode(.middle).textSelection(.enabled)
                    }
                    TextField("Name", text: $model.name)
                    if model.logins.count > 1 {
                        Picker("Account", selection: $model.loginId) {
                            ForEach(model.logins) { Text(model.title(of: $0)).tag(Optional($0.id)) }
                        }
                    }
                }
                .formStyle(.columns)
                if model.isKnown { Text("You are already subscribed to this calendar.").font(.callout) }
                if model.phase == .failed {
                    Text("The subscription could not be added. Try again later.").font(.callout)
                }
                if model.logins.isEmpty { Text("Sign in to an account with calendars first.").font(.callout) }
            }
            HStack {
                Spacer()
                if model.phase == .done {
                    Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Subscribe") { Task { await model.subscribe() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canSubscribe)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(theme.metrics.spacing.loose)
        .frame(width: Self.width)
        .navigationTitle("Subscribe")
        .task(id: session.calendar.catalog.logins) { await model.calendarsChanged() }
    }
}
