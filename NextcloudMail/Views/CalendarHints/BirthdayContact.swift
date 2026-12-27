// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NextcloudUI
import SwiftUI

/// "Show Contact" and "Write" on a birthday.
///
/// The server's birthday calendar gives the event the `UID` of the card, which is the join. The buttons go
/// through ``SystemEvents``: an event is also opened in a popover, which is a window of its own without a
/// composer or a contact list.
struct BirthdayContact: View {
    let objectId: Int64
    let loginId: Int64
    let shell: CalendarShell

    @Environment(\.ncTheme) private var theme
    @State private var person: Person?

    nonisolated struct Person: Equatable, Sendable {
        let contactId: Int64
        let email: String?
        let accountId: Int64?
    }

    var body: some View {
        HStack(spacing: theme.metrics.spacing.tight) {
            if let person {
                Button("Show Contact") { SystemEvents.shared.post(.contact(person.contactId)) }
                if let mailto = person.email.flatMap(ContactCardContentLinks.mailto) {
                    Button("Write") {
                        SystemEvents.shared.post(
                            person.accountId.map { .composeFrom(accountId: $0, mailto: mailto) }
                                ?? .compose(mailto: mailto))
                    }
                }
            }
        }
        .padding(.bottom, person == nil ? 0 : theme.metrics.spacing.standard)
        .task(id: objectId) { person = await Self.find(objectId, loginId: loginId, in: shell.store) }
    }

    /// Nil for anything but a birthday, and when the contact is not on this Mac.
    static func find(_ objectId: Int64, loginId: Int64, in store: MailStore) async -> Person? {
        guard let object = try? await store.calendarObject(id: objectId),
            let event = (try? ICalendar.parse(object.ics))?.events.first,
            // Days of death and anniversaries have a card as well, and nobody writes for those.
            event.component.property("X-NEXTCLOUD-BC-FIELD-TYPE")?.rawValue.uppercased() == "BDAY",
            let uid = event.uid, let contact = try? await store.contact(uid: uid, loginId: loginId),
            let id = contact.id
        else { return nil }
        let emails = (try? await store.contactEmails(contactId: id)) ?? []
        var accountId: Int64?
        if let identity = try? await store.logins().first(where: { $0.id == loginId })?.identity {
            accountId = try? await store.accounts(identity: identity).first?.id
        }
        return Person(
            contactId: id, email: (emails.first(where: \.isPreferred) ?? emails.first)?.email, accountId: accountId)
    }
}
