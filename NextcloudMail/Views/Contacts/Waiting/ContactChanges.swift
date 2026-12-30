// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Observation

/// The changes of contacts, address books and shares that are not on the server yet, of every login: how
/// many for the sidebar's footer, and which for its sheet (ADR-0278).
@MainActor
@Observable
final class ContactChanges {
    /// Why a change is still here.
    nonisolated enum Reason: Hashable, CaseIterable, Sendable {
        case refused, duplicate, changedAgain, changedSinceCopied
        /// Nothing is wrong with it but the time it takes, or the connection.
        case waiting

        init(_ reason: ContactProblem.Reason) {
            self =
                switch reason {
                case .refused: .refused
                case .duplicate: .duplicate
                case .changedAgain: .changedAgain
                case .changedSinceCopied: .changedSinceCopied
                }
        }
    }

    nonisolated struct Item: Identifiable, Equatable, Sendable {
        /// Of the oldest row, which is what the queue takes back.
        let id: Int64
        let loginId: Int64
        let reason: Reason
        /// The contact, or the address book.
        let name: String
        /// What was to happen to it.
        let what: String
    }

    nonisolated struct Counts: Equatable, Sendable {
        var problems = 0
        var waiting = 0
    }

    private(set) var counts = Counts()
    /// Whether the waiting ones have been there long enough to be worth a line. Most are gone in a second.
    private(set) var showsWaiting = false
    /// Moves with every change of the queue.
    private(set) var revision = 0

    private let store: MailStore
    @ObservationIgnored private let drainer: @MainActor (_ loginId: Int64) -> OperationDrainer?
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?

    /// - Parameter drainer: the login's own, which takes a change back.
    init(
        store: MailStore, patience: Duration = .seconds(3),
        drainer: @escaping @MainActor (_ loginId: Int64) -> OperationDrainer?
    ) {
        self.store = store
        self.patience = patience
        self.drainer = drainer
        observation = Task { [weak self] in
            // An import changes the queue many times a second. Only the newest state counts.
            for await rows in SystemIntegration.throttled(store.observeLoginOperations()) {
                let counts = await Self.count(rows)
                guard let self else { return }
                update(counts)
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    deinit {
        observation?.cancel()
        timer?.cancel()
    }

    var isShown: Bool { counts.problems > 0 || showsWaiting }

    private func update(_ new: Counts) {
        revision += 1
        if counts != new { counts = new }
        if new.waiting == 0 {
            timer?.cancel()
            (timer, showsWaiting) = (nil, false)
        } else if timer == nil {
            timer = Task { [weak self, patience] in
                try? await Task.sleep(for: patience)
                if !Task.isCancelled { self?.showsWaiting = true }
            }
        }
    }

    // MARK: - Taking back

    /// - Returns: false when the login is not running, and nothing was taken back.
    func discard(_ items: [Item]) async -> Bool {
        for item in items {
            guard let drainer = drainer(item.loginId) else { return false }
            await drainer.discard(operationId: item.id)
        }
        return true
    }

    /// Sends everything once more, the calendars' changes of those logins as well.
    func retry() async {
        let loginIds = Set(((try? await store.pendingContactRows()) ?? []).compactMap(\.loginId))
        for id in loginIds { await drainer(id)?.retryAll() }
    }

    // MARK: - Reading the queue

    nonisolated static func isContactChange(_ row: PendingOperationRecord) -> Bool {
        row.kind.hasPrefix("contact") || row.kind.hasPrefix("addressBook")
    }

    /// Off the main actor: an import leaves hundreds of rows, and each one is JSON.
    @concurrent
    nonisolated static func count(_ rows: [PendingOperationRecord]) async -> Counts {
        let rows = rows.filter(isContactChange)
        let problems = problems(in: rows)
        let stopped = Set(ContactProblem.Reason.allCases.map(\.rawValue))
        return Counts(
            problems: problems.count,
            waiting: rows.count { row in row.lastError.map { !stopped.contains($0) } ?? true })
    }

    private nonisolated static func problems(
        in rows: [PendingOperationRecord]
    ) -> [(loginId: Int64, problem: ContactProblem)] {
        Dictionary(grouping: rows, by: \.loginId).flatMap { loginId, rows in
            loginId.map { id in ContactProblem.all(in: rows).map { (id, $0) } } ?? []
        }
    }

    /// Every change with the name of what it is about, oldest first.
    func items() async -> [Item] { await Self.items(store) }

    @concurrent
    private nonisolated static func items(_ store: MailStore) async -> [Item] {
        let rows = (try? await store.pendingContactRows()) ?? []
        let problems = Dictionary(problems(in: rows).map { ($0.problem.id, $0.problem) }) { first, _ in first }
        let stopped = Set(ContactProblem.Reason.allCases.map(\.rawValue))
        var books: [Int64: String] = [:]
        for loginId in Set(rows.compactMap(\.loginId)) {
            for book in (try? await store.addressBooks(loginId: loginId)) ?? [] {
                if let id = book.id { books[id] = book.displayName }
            }
        }
        var items: [Item] = []
        var seen: Set<String> = []
        for row in rows {
            guard let write = DAVWrite(record: row), let loginId = row.loginId else { continue }
            let reason: Reason
            if let problem = problems[write.operationId] {
                reason = Reason(problem.reason)
            } else if row.lastError.map(stopped.contains) != true {
                reason = .waiting
            } else {
                // Sent together with the one it is listed under.
                continue
            }
            let text = await text(of: write, books: books, store: store)
            // Two edits of one contact are one line.
            let subject = write.payload.contactId.map(String.init) ?? write.payload.href ?? ""
            let key = [row.kind, subject, write.payload.sharee ?? "", "\(loginId)"].joined(separator: "|")
            guard seen.insert(key).inserted else { continue }
            items.append(
                Item(id: write.operationId, loginId: loginId, reason: reason, name: text.name, what: text.what))
        }
        return items
    }

    private nonisolated static func text(
        of write: DAVWrite, books: [Int64: String], store: MailStore
    ) async -> (name: String, what: String) {
        let payload = write.payload
        let book =
            payload.displayName.flatMap { payload.sharee == nil ? $0 : nil } ?? payload.addressBookId.flatMap {
                books[$0]
            }
            ?? payload.before.addressBook?.displayName ?? payload.before.displayName
            ?? String(localized: "Address book")
        let sharee =
            payload.displayName ?? payload.before.share?.displayName
            ?? payload.sharee.map(AddressBookSharing.lastPart) ?? ""
        switch write.kind {
        case .addressBookCreate: return (book, String(localized: "New address book"))
        case .addressBookUpdate: return (book, String(localized: "Name, or shown or hidden"))
        case .addressBookDelete:
            return (
                book,
                payload.before.addressBook?.canBeLeft == true
                    ? String(localized: "Unshare from you") : String(localized: "Delete the address book")
            )
        case .addressBookShare: return (book, String(localized: "Share with \(sharee)"))
        case .addressBookUnshare: return (book, String(localized: "Stop sharing with \(sharee)"))
        case .contactSocialSetting:
            return (String(localized: "Contacts settings"), String(localized: "Update avatars from social media"))
        default: break
        }
        var name: String?
        if let id = payload.contactId, let contact = (try? await store.contact(id: id)) ?? nil {
            name = contact.displayName
        }
        if name == nil {
            name =
                [payload.body, payload.before.body].lazy.compactMap(\.self)
                .compactMap { (try? VCardParser.parse($0))?.first?.formattedName }.first
        }
        let what =
            switch write.kind {
            case .contactPut:
                payload.before.existed ? String(localized: "Change") : String(localized: "New contact")
            case .contactDelete: String(localized: "Delete")
            case .contactMove:
                payload.destinationAddressBookId.flatMap { books[$0] }.map { String(localized: "Move to “\($0)”") }
                    ?? String(localized: "Move")
            case .contactFavorite:
                payload.enabled == true
                    ? String(localized: "Add to favorites") : String(localized: "Remove from favorites")
            default: String(localized: "Get a picture")
            }
        return (name.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "No name"), what)
    }
}

extension MailStore {
    /// Every queued change of a contact or an address book, of every login, oldest first.
    nonisolated fileprivate func pendingContactRows() async throws -> [PendingOperationRecord] {
        var rows: [PendingOperationRecord] = []
        for login in try await logins() {
            guard let id = login.id else { continue }
            rows += try await pendingOperations(loginId: id).filter(ContactChanges.isContactChange)
        }
        return rows.sorted { ($0.id ?? 0) < ($1.id ?? 0) }
    }
}

nonisolated extension ContactChanges.Reason {
    var title: String {
        switch self {
        case .refused: String(localized: "Not accepted by the server")
        case .duplicate: String(localized: "Already in that address book")
        case .changedAgain: String(localized: "Changed on the server at the same time")
        case .changedSinceCopied: String(localized: "Changed after they were copied")
        case .waiting: String(localized: "Waiting to be sent")
        }
    }

    var explanation: String {
        switch self {
        case .refused:
            String(localized: "The address book may be read-only or gone, or sharing with them is not allowed.")
        case .duplicate:
            String(
                localized: "The address book has a card of the same contact. Discard leaves the contact where it was.")
        case .changedAgain:
            String(localized: "Somebody changed the contact while yours was being saved. Try again, or keep theirs.")
        case .changedSinceCopied:
            String(
                localized:
                    "The copy or the merged contact is saved. The original has changed since, so it was not deleted. Discard keeps both."
            )
        case .waiting: String(localized: "They are sent as soon as your server can be reached.")
        }
    }
}
