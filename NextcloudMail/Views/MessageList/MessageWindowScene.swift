// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import NextcloudUI
import SwiftUI

/// "Open in New Window": one message, alone, in its own window.
///
/// A `WindowGroup` keyed by the local message id, so opening the same message twice brings
/// its window forward instead of opening a second, and the window restores across a relaunch
/// like the main one. The message view inside is the same `MessageView` the detail column
/// draws, reading the same mirror; nothing here can reach the network either.
struct MessageWindowScene: Scene {
    static let id = "message"

    let session: AppSession

    var body: some Scene {
        WindowGroup(String(localized: "Message"), id: Self.id, for: Int64.self) { $messageId in
            MessageWindow(session: session, messageId: messageId)
                .opensCalendarLinks()
                .environment(session)
                .ncTheme(session.theme)
        }
        .defaultSize(width: 720, height: 640)
        // Links are `SystemAppDelegate`'s; see the main `WindowGroup` in `NextcloudMailApp`.
        .handlesExternalEvents(matching: [])
    }
}

/// The window's content: the message, once its account is known.
///
/// The account decides which server's services the view is built with (the detail column's
/// `.id(accountId)` reasoning), and it is one read of the message row.
private struct MessageWindow: View {
    let session: AppSession
    let messageId: Int64?

    @State private var accountId: Int64?
    @State private var subject: String?
    /// This window's own reading of the server preferences, for `thread-order`: the main
    /// window's store lives in that window's environment, which this one does not inherit.
    @State private var listPreferences: MessageListPreferenceStore

    init(session: AppSession, messageId: Int64?) {
        self.session = session
        self.messageId = messageId
        _listPreferences = State(initialValue: MessageListWiring.makePreferences(session: session))
    }

    var body: some View {
        Group {
            if let messageId, let accountId, let services = session.messageServices(accountId: accountId) {
                MessageView(
                    services: services,
                    messageId: messageId,
                    isOffline: session.status.isOffline
                )
                .id(accountId)
            } else {
                ContentUnavailableView {
                    Label {
                        Text("No message")
                    } icon: {
                        MailSymbol.inbox.view(size: .large, label: .decorative)
                    }
                }
            }
        }
        .environment(listPreferences)
        .task { listPreferences.start() }
        // A closed window's observations would otherwise outlive it.
        .onDisappear { listPreferences.stop() }
        .navigationTitle(subject ?? String(localized: "Message"))
        .task(id: messageId) {
            guard let messageId, let message = try? await session.store.message(id: messageId) else {
                accountId = nil
                return
            }
            accountId = message.accountId
            subject = message.subject
        }
    }
}
