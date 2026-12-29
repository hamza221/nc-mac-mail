// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailStore
import NextcloudUI
import SwiftUI

/// The Contacts section's caption with its ⋯ menu: Manage address books…, Import contacts…,
/// Contacts settings… ([ux-spec.md](../../../../docs/product/ux-spec.md#address-books-import-merge-ws-36)).
///
/// Also where a missing address book is created, because it is there for as long as the Contacts section is.
struct AddressBooksSectionHeader: View {
    let title: String
    let model: ContactsLoginModel

    @Environment(AppSession.self) private var session
    @Environment(ContactsBrowser.self) private var browser
    @State private var route: Route?

    enum Route: String, Identifiable {
        case manage
        case importCards
        case settings
        var id: String { rawValue }
    }

    var body: some View {
        HStack {
            NCNavigationCaption(title)
            Spacer()
            Menu {
                Button("Manage address books…") { route = .manage }
                Button("Import contacts…") { route = .importCards }
                Divider()
                Button("Contacts settings…") { route = .settings }
            } label: {
                MailSymbol.more.view(size: .small, label: .text("Address books and contacts settings"))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(String(localized: "Address books and contacts settings"))
        }
        .sheet(item: $route) { route in
            switch route {
            case .manage: AddressBooksSheet(sessionId: model.sessionId)
            case .importCards: ContactImportSheet(sessionId: model.sessionId)
            case .settings: ContactsSettingsView(sessionId: model.sessionId)
            }
        }
        .task(id: AddressBookActions.needsBook(model.books)) {
            guard AddressBookActions.needsBook(model.books),
                let account = session.accounts.first(where: { $0.id == model.sessionId })
            else { return }
            // At launch the address books are there before the login's queue is.
            while !Task.isCancelled, browser.actions(sessionId: model.sessionId)?.queue == nil {
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled, let actions = browser.actions(sessionId: model.sessionId) else { return }
            do {
                try await AddressBookActions(actions).createMissingBook(
                    books: model.books,
                    fallbackHome: AddressBookActions.fallbackHome(serverURL: account.server, userId: account.loginName))
            } catch {
                ContactsBrowser.logger.error(
                    "no address book created: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }
}
