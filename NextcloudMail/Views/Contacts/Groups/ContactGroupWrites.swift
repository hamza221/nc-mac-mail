// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync

/// How a group action went, by contact.
nonisolated struct ContactGroupResult: Equatable, Sendable {
    var changed = 0
    var failed = 0
}

/// The writes of the group actions: one `contactPut` for each card (ADR-0154, ADR-0268).
extension ContactsActions {
    /// Changes the groups of these contacts, one after the other.
    ///
    /// Each card is read again right before it is changed, because a sync may have replaced it
    /// since the list was drawn. A contact that is gone or needs no change is passed over, and one
    /// that cannot be written does not stop the others.
    func changeGroups(
        _ change: ContactGroupChange, of contactIds: [Int64], in writableBooks: Set<Int64>, now: Date = Date(),
        progress: @MainActor (Int) -> Void = { _ in }
    ) async throws -> ContactGroupResult {
        guard let queue else { throw Failure.noQueue }
        let revision = ContactDraft.revision(now)
        var result = ContactGroupResult()
        for (index, id) in contactIds.enumerated() {
            do {
                if let payload = try await Self.payload(
                    change, contactId: id, writableBooks: writableBooks, loginId: loginId, store: store,
                    revision: revision)
                {
                    try await queue.perform(.contactPut(payload), loginId: loginId)
                    result.changed += 1
                }
            } catch {
                ContactsBrowser.logger.error(
                    "group change not queued: \(String(describing: type(of: error)), privacy: .public)")
                result.failed += 1
            }
            progress(index + 1)
        }
        return result
    }

    /// Off the main actor: a card may carry a picture, and is parsed and written out whole.
    @concurrent
    private nonisolated static func payload(
        _ change: ContactGroupChange, contactId: Int64, writableBooks: Set<Int64>, loginId: Int64, store: MailStore,
        revision: String
    ) async throws -> DAVWritePayload? {
        guard let contact = try await store.contact(id: contactId) else { return nil }
        guard writableBooks.contains(contact.addressBookId) else { throw Failure.readOnly }
        guard var card = try VCardParser.parse(contact.vcard).first else { throw Failure.unreadable }
        guard let groups = change.groups(from: card.categories) else { return nil }
        card.categories = groups
        card.setProperty("REV", to: revision)
        return ContactWriteHandler.putPayload(
            loginId: loginId, addressBookId: contact.addressBookId, existing: contact, card: card)
    }
}
