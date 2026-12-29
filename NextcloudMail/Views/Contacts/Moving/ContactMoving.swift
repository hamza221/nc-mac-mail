// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import NCMailSync
import Observation

/// A contact to open in the editor once it is in the address book it was added to.
@MainActor
@Observable
final class ContactMoving {
    struct EditRequest: Equatable {
        let contactId: Int64
        let addressBookId: Int64
    }

    var editing: EditRequest?
}

/// An address book a contact can go to, and whose it is where there are several logins.
struct ContactDestinations: Identifiable, Equatable {
    /// `AccountSession.id`.
    let id: String
    /// Nil with one login.
    let title: String?
    let books: [AddressBookRecord]

    /// - Parameter home: the login whose contacts these are, which comes first.
    @MainActor
    static func all(_ accounts: [AccountSession], home: String, browser: ContactsBrowser) -> [ContactDestinations] {
        let logins = ContactImportLogin.all(accounts)
        return (logins.filter { $0.id == home } + logins.filter { $0.id != home }).compactMap { login in
            let books = VCardImportPlan.targets(browser.login(login.id).books)
            return books.isEmpty
                ? nil : ContactDestinations(id: login.id, title: logins.count > 1 ? login.title : nil, books: books)
        }
    }

    func without(_ bookId: Int64?) -> ContactDestinations? {
        let left = books.filter { $0.id != bookId }
        return left.isEmpty ? nil : ContactDestinations(id: id, title: title, books: left)
    }
}

extension ContactsBrowser {
    /// Moves contacts to another address book, of this login or of another one, and says afterwards which
    /// stayed and why (ADR-0153).
    ///
    /// - Parameter opensEditor: for one contact of Recently contacted, which was only seen in a mail and has
    ///   little more than an address.
    func move(
        _ contacts: [ContactRecord], to book: AddressBookRecord, sessionId: String, opensEditor: Bool = false
    ) async {
        guard let target = book.id, let queue = queueForMoving(sessionId) else { return }
        let model = login(sessionId)
        do {
            let result = try await model.updatingOnce {
                try await queue.contacts.move(contacts.compactMap(\.id), to: target)
            }
            // Those of another login are not in this list any more.
            if book.loginId != model.loginId { selection.subtract(result.moved) }
            if opensEditor, let id = result.moved.first {
                reveal(id)
                moving.editing = .init(contactId: id, addressBookId: target)
            }
            failure = ContactMoveText.stayed(result, among: contacts, book: Self.name(book))
        } catch {
            failure = AddressBookActions.message(for: error)
        }
    }

    /// Adds a copy of each contact to an address book. The copy of a single one is selected.
    func clone(_ contacts: [ContactRecord], into book: AddressBookRecord, sessionId: String) async {
        guard let target = book.id, let queue = queueForMoving(sessionId) else { return }
        let model = login(sessionId)
        var copies: [Int64] = []
        var skipped: [ContactRecord] = []
        var refusal: (any Error)?
        await model.updatingOnce {
            for contact in contacts {
                guard let id = contact.id else { continue }
                do {
                    if let copy = try await queue.contacts.clone(id, into: target) { copies.append(copy) }
                } catch ContactWriteError.noSuchContact, ContactWriteError.unreadable {
                    skipped.append(contact)
                } catch {
                    refusal = error
                    break
                }
            }
        }
        if let refusal {
            failure = AddressBookActions.message(for: refusal)
        } else {
            failure = ContactMoveText.notCloned(skipped)
        }
        if contacts.count == 1, let copy = copies.first, book.loginId == model.loginId { reveal(copy) }
    }

    private func queueForMoving(_ sessionId: String) -> MutationQueue? {
        guard let queue = actions(sessionId: sessionId)?.queue else {
            failure = AddressBookActions.message(for: AddressBookActions.Failure.noQueue)
            return nil
        }
        return queue
    }

    private static func name(_ book: AddressBookRecord) -> String {
        book.displayName ?? String(localized: "Address book")
    }
}

/// What is said about contacts that stayed where they were.
nonisolated enum ContactMoveText {
    typealias Reason = ContactMoveResult.Reason

    /// Nil when all of them went.
    static func stayed(_ result: ContactMoveResult, among contacts: [ContactRecord], book: String) -> String? {
        guard let first = result.skipped.first else { return nil }
        if result.skipped.count == 1 {
            return one(first.reason, name(contacts.first { $0.id == first.contactId }), book: book)
        }
        // In the order they came up.
        var reasons: [Reason] = []
        for skipped in result.skipped where !reasons.contains(skipped.reason) { reasons.append(skipped.reason) }
        let lines = reasons.map { reason in
            many(reason, result.skipped.count { $0.reason == reason }, book: book)
        }
        return ([String(localized: "\(result.skipped.count) contacts stayed where they are:")] + lines)
            .joined(separator: "\n")
    }

    static func notCloned(_ contacts: [ContactRecord]) -> String? {
        switch contacts.count {
        case 0: nil
        case 1: String(localized: "“\(name(contacts[0]))” could not be copied, because its card cannot be read.")
        default:
            String(localized: "\(contacts.count) contacts could not be copied, because their cards cannot be read.")
        }
    }

    private static func name(_ contact: ContactRecord?) -> String {
        contact?.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "No name")
    }

    private static func one(_ reason: Reason, _ name: String, book: String) -> String {
        switch reason {
        case .alreadyThere: String(localized: "“\(name)” is in “\(book)” already.")
        case .duplicate: String(localized: "“\(book)” has this contact already, so “\(name)” stayed where it is.")
        case .cannotBeRemoved:
            String(localized: "“\(name)” is in an address book that does not let contacts go. You can clone it.")
        case .stillArriving:
            String(localized: "“\(name)” is still on its way from your other account. Try again in a moment.")
        case .gone: String(localized: "“\(name)” is not here any more.")
        }
    }

    private static func many(_ reason: Reason, _ count: Int, book: String) -> String {
        switch (reason, count) {
        case (.alreadyThere, 1): String(localized: "1 is in “\(book)” already.")
        case (.alreadyThere, _): String(localized: "\(count) are in “\(book)” already.")
        case (.duplicate, 1): String(localized: "1 has a copy in “\(book)”.")
        case (.duplicate, _): String(localized: "\(count) have a copy in “\(book)”.")
        case (.cannotBeRemoved, 1): String(localized: "1 is in an address book that does not let contacts go.")
        case (.cannotBeRemoved, _):
            String(localized: "\(count) are in an address book that does not let contacts go.")
        case (.stillArriving, 1): String(localized: "1 is still on its way from your other account.")
        case (.stillArriving, _): String(localized: "\(count) are still on their way from your other account.")
        case (.gone, 1): String(localized: "1 is not here any more.")
        case (.gone, _): String(localized: "\(count) are not here any more.")
        }
    }
}
