// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// The Calendar tab: the web client's calendar settings, and what only this app has
/// ([ux-spec.md](../../../../docs/product/ux-spec.md#calendar-settings-ws-59)).
struct CalendarSettingsView: View {
    let session: AppSession

    @State private var model: CalendarLoginsModel
    @AppStorage(SettingsTab.preferredTabKey) private var selectedTab = SettingsTab.general

    init(session: AppSession) {
        self.session = session
        _model = State(
            initialValue: CalendarLoginsModel(
                store: session.store, writer: session.calendar.writer,
                check: { [engine = session.engine] in
                    await engine.serverFeatures(sessionId: $0)?.check() ?? false
                }))
    }

    /// For a test that watches what the page does.
    init(session: AppSession, model: CalendarLoginsModel) {
        self.session = session
        _model = State(initialValue: model)
    }

    private var shell: CalendarShell { session.calendar }

    var body: some View {
        Form {
            // Nothing to draw differently without a calendar. The logins stay: one of them can get its
            // birthday calendar back here.
            if shell.catalog.hasCalendars {
                CalendarPreferenceSections(shell: shell, filesSession: session.accounts.first?.id)
                CalendarAlertSection(settings: session.reminders.settings)
            }
            if let failure = model.failure { NCNoteCard(.error) { Text(failure) } }
            ForEach(model.logins) { login in
                CalendarLoginSection(model: model, login: login, isOffline: session.status.isOffline)
            }
            Section {
                if shell.catalog.hasCalendars { CalendarGridLegend() }
                LabeledContent("Keyboard shortcuts") {
                    Button("Show…") { selectedTab = .shortcuts }
                        .accessibilityLabel(Text("Show the keyboard shortcuts"))
                }
            } header: {
                if shell.catalog.hasCalendars { Text("What the styles mean") }
            }
        }
        .formStyle(.grouped)
        .onChange(of: session.accounts.map(\.id), initial: true) {
            model.watch(session.accounts.map { ($0.id, $0.identity) })
        }
        .onDisappear { model.stop() }
    }
}
