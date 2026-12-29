// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import CoreTransferable
import UniformTypeIdentifiers

/// Contacts on their way from the list to a group in the sidebar: local ids and nothing of what is
/// on the cards (``MessageDragPayload``).
nonisolated struct ContactDragPayload: Codable, Hashable, Sendable, Transferable {
    let contactIds: [Int64]
    /// `AccountSession.id`. A group belongs to one login, and so do its members.
    let sessionId: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .ncMailContactDrag)
    }
}

extension UTType {
    nonisolated static let ncMailContactDrag = UTType(
        exportedAs: "com.nextcloud.mail.contact-drag", conformingTo: .data)
}

extension ContactsBrowser {
    /// The whole selection when the dragged row is part of it, as in the message list.
    func dragPayload(for contactId: Int64, sessionId: String) -> ContactDragPayload {
        ContactDragPayload(
            contactIds: selection.contains(contactId) ? selection.sorted() : [contactId], sessionId: sessionId)
    }
}
