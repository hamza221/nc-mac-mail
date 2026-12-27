// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailSync
import NextcloudUI
import SwiftUI

/// The people who may act for a login: the list, adding somebody, taking it back.
struct CalendarDelegatesView: View {
    @State private var model: CalendarDelegatesModel

    @Environment(\.ncTheme) private var theme

    init(model: CalendarDelegatesModel) { _model = State(initialValue: model) }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
            Text(
                "Delegates see all of your calendars. An editor can also change events and answer invitations in your name."
            )
            .font(.callout).fixedSize(horizontal: false, vertical: true)
            if model.isOffline {
                CalendarFailureLine(
                    text: String(localized: "You are offline. Changing delegates needs a connection to your server."))
            }
            Group {
                CalendarPeopleField(
                    search: model.search, prompt: String(localized: "Search for somebody on this server"),
                    results: model.found
                ) { person in
                    Button("Add as Viewer") { Task { await model.add(person, .read) } }
                        .accessibilityLabel(Text("Add \(person.name) as a viewer"))
                    Button("Add as Editor") { Task { await model.add(person, .write) } }
                        .accessibilityLabel(Text("Add \(person.name) as an editor"))
                }
                list
            }
            .disabled(model.isOffline)
            if let failure = model.failure { CalendarFailureLine(text: failure) }
        }
        .task { await model.observe() }
        .alert(
            "Revoke access?",
            isPresented: Binding(get: { model.revoking != nil }, set: { if !$0 { model.revoking = nil } }),
            presenting: model.revoking
        ) { delegate in
            Button("Revoke Access", role: .destructive) { Task { await model.revoke(delegate) } }
            Button("Cancel", role: .cancel) {}
        } message: { delegate in
            Text("\(delegate.name) will not see your calendars any more, and can no longer act in your name.")
        }
    }

    @ViewBuilder
    private var list: some View {
        if let delegates = model.delegates {
            if delegates.isEmpty {
                Text("Nobody acts for you.").foregroundStyle(.secondary)
            } else {
                VStack(spacing: theme.metrics.spacing.standard) { ForEach(delegates) { row($0) } }
            }
        } else if model.isAsking {
            ProgressView().controlSize(.small)
        }
    }

    private func row(_ delegate: CalendarDelegate) -> some View {
        CalendarPersonRow(name: delegate.name, detail: delegate.email, kind: .user) {
            if model.busy.contains(delegate.url) { ProgressView().controlSize(.small) }
            Picker(
                "What \(delegate.name) can do",
                selection: Binding(
                    get: { delegate.access }, set: { new in Task { await model.setAccess(delegate, new) } })
            ) {
                Text("Viewer").tag(DelegateAccess.read)
                Text("Editor").tag(DelegateAccess.write)
            }
            .labelsHidden()
            .fixedSize()
            Button("Revoke…") { model.revoking = delegate }
                .accessibilityLabel(Text("Revoke access of \(delegate.name)"))
        }
        .disabled(model.busy.contains(delegate.url))
    }
}

struct CalendarDelegatesSheet: View {
    let center: CalendarManagementCenter
    @State private var loginId: String

    @Environment(\.dismiss) private var dismiss

    init(login: String, center: CalendarManagementCenter) {
        self.center = center
        _loginId = State(initialValue: login)
    }

    /// Only where the server has it.
    private var logins: [CalendarLogin] {
        center.shell?.catalog.logins.filter { center.has(.delegation, $0) } ?? []
    }

    var body: some View {
        CalendarManagementFrame(title: String(localized: "Delegates"), width: 540) {
            CalendarLoginPicker(logins: logins, selection: $loginId)
            if let login = logins.first(where: { $0.id == loginId }) {
                CalendarDelegatesView(model: CalendarDelegatesModel(login: login, center: center)).id(loginId)
            }
        } buttons: {
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
    }
}
