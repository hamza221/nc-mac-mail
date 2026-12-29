// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import SwiftUI

/// **Move to** and **Clone into**, or **Add to address book** for contacts of Recently contacted, each with
/// the address books that take contacts. For one contact and for a selection
/// ([ux-spec.md](../../../../docs/product/ux-spec.md#moving-and-cloning-contacts)).
struct ContactMovingMenu: View {
    let contacts: [ContactRecord]
    let sessionId: String

    @Environment(AppSession.self) private var session
    @Environment(ContactsBrowser.self) private var browser

    var body: some View {
        let model = browser.login(sessionId)
        let sources = Set(contacts.map(\.addressBookId)).compactMap(model.book(id:))
        let destinations = ContactDestinations.all(session.accounts, home: sessionId, browser: browser)
        let isRecent = !sources.isEmpty && sources.allSatisfy(ContactsListing.isRecentlyContacted)
        // Where all of them are already is no place to go.
        let elsewhere = destinations.compactMap { $0.without(sources.count == 1 ? sources[0].id : nil) }
        Menu(isRecent ? "Add to address book" : "Move to") {
            ContactDestinationButtons(destinations: elsewhere) { book in
                Task {
                    await browser.move(
                        contacts, to: book, sessionId: sessionId, opensEditor: isRecent && contacts.count == 1)
                }
            }
        }
        .disabled(elsewhere.isEmpty || !sources.contains(where: \.canRemoveCards))
        Menu("Clone into") {
            ContactDestinationButtons(destinations: destinations) { book in
                Task { await browser.clone(contacts, into: book, sessionId: sessionId) }
            }
        }
        .disabled(destinations.isEmpty)
    }
}

private struct ContactDestinationButtons: View {
    let destinations: [ContactDestinations]
    let choose: (AddressBookRecord) -> Void

    var body: some View {
        ForEach(destinations) { login in
            let labels = Disambiguation.labels(
                login.books.map { book in
                    .init(
                        name: book.displayName ?? String(localized: "Address book"), detail: nil,
                        extras: [
                            book.sharedBy.map { String(localized: "shared by \(AddressBookSharing.lastPart($0))") }
                        ]
                    )
                })
            Section {
                ForEach(Array(zip(login.books, labels)), id: \.0.id) { book, label in
                    Button(label.text) { choose(book) }
                }
            } header: {
                if let title = login.title { Text(verbatim: title) }
            }
        }
    }
}

extension View {
    /// Opens the editor when this contact has just been added to an address book, and not before the card
    /// says so: until then it is still read-only.
    func editsWhenAdded(_ contact: ContactRecord, _ edit: @escaping () -> Void) -> some View {
        modifier(ContactEditRequestModifier(contact: contact, edit: edit))
    }
}

private struct ContactEditRequestModifier: ViewModifier {
    let contact: ContactRecord
    let edit: () -> Void

    @Environment(ContactsBrowser.self) private var browser

    func body(content: Content) -> some View {
        let isAsked = browser.moving.editing.map {
            $0.contactId == contact.id && $0.addressBookId == contact.addressBookId
        }
        content.onChange(of: isAsked == true, initial: true) { _, isAsked in
            guard isAsked else { return }
            browser.moving.editing = nil
            edit()
        }
    }
}
