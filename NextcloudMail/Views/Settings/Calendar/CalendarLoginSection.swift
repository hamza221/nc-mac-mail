// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NextcloudUI
import SwiftUI

/// One login: where its invitations go, its birthday calendar, its addresses, and its server.
struct CalendarLoginSection: View {
    let model: CalendarLoginsModel
    let login: CalendarLoginsModel.Login
    let isOffline: Bool

    @Environment(\.openURL) private var openURL
    @Environment(\.ncTheme) private var theme

    var body: some View {
        Section {
            if !login.choices.isEmpty, ServerFeature.defaultInvitationCalendar.isAvailable(on: login.snapshot) {
                Picker(
                    "Default calendar for invitations",
                    selection: Binding(
                        get: { login.defaultCalendar },
                        set: { id in if let id { Task { await model.setDefaultCalendar(id, of: login) } } })
                ) {
                    // The server names one always; until it was read none is chosen.
                    if login.defaultCalendar.map({ id in !login.choices.contains { $0.id == id } }) ?? true {
                        Text(verbatim: "").tag(login.defaultCalendar)
                    }
                    ForEach(login.choices) { calendar in
                        Label {
                            Text(verbatim: calendar.name)
                        } icon: {
                            EventSwatch.image(calendar.color)
                        }
                        .tag(Int64?(calendar.id))
                    }
                }
            }
            Toggle(
                isOn: Binding(
                    get: { login.hasBirthdays }, set: { isOn in Task { await model.setBirthdays(isOn, of: login) } })
            ) {
                Text("Birthday calendar")
                Text("The birthdays of your contacts, written by the server.")
            }
            .disabled(login.loginId == nil)
            if let page = login.availabilityPage {
                LabeledContent("Availability") {
                    Button("Open in Browser…") { openURL(page) }
                        .accessibilityLabel(Text("Open the availability settings in the browser"))
                }
            }
            if let address = login.davAddress { CopyableAddress(title: "CalDAV address", address: address) }
            if let address = login.principalAddress {
                CopyableAddress(title: "Server address for iOS and macOS", address: address)
            }
            server
        } header: {
            Text(
                verbatim: String(
                    format: String(localized: "%@ on %@"), login.name, login.server.host(percentEncoded: false) ?? ""))
        }
    }

    private var server: some View {
        LabeledContent {
            HStack(spacing: theme.metrics.spacing.tight) {
                if model.checks[login.id] == .running {
                    ProgressView().controlSize(.small).accessibilityLabel(Text("Checking"))
                }
                Button("Check Server Features") { Task { await model.check(login) } }
                    .disabled(isOffline || model.checks[login.id] == .running)
            }
        } label: {
            Text(verbatim: serverName)
            Text(verbatim: lastCheck)
        }
    }

    private var serverName: String {
        login.snapshot.map { String(localized: "Nextcloud \($0.version.description)") } ?? String(localized: "Server")
    }

    private var lastCheck: String {
        if model.checks[login.id] == .failed {
            return String(localized: "The server did not answer. Nothing has changed.")
        }
        let last = SettingsFormatting.lastSync(login.snapshot.map { Int64($0.checkedAt.timeIntervalSince1970) })
        return String(localized: "Checked: \(last)")
    }
}

/// An address with a Copy button, which says for a moment that it did.
struct CopyableAddress: View {
    let title: LocalizedStringKey
    let address: URL
    var pasteboard = NSPasteboard.general

    @State private var copies = 0
    @State private var isCopied = false

    var body: some View {
        LabeledContent {
            Button(isCopied ? "Copied" : "Copy") {
                pasteboard.clearContents()
                pasteboard.setString(address.absoluteString, forType: .string)
                copies += 1
            }
        } label: {
            Text(title)
            Text(verbatim: address.absoluteString).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
        }
        .task(id: copies) {
            guard copies > 0 else { return }
            isCopied = true
            try? await Task.sleep(for: .seconds(2))
            isCopied = false
        }
    }
}
