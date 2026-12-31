// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import Observation
import SwiftUI

/// Whom one address book is shared with, live from the mirror, with what still waits and what the server
/// refused (ADR-0155).
@MainActor
@Observable
final class AddressBookSharing {
    struct Row: Identifiable, Equatable {
        let share: AddressBookShareRecord
        /// The change of it that the server refused.
        let problem: ContactProblem?

        var id: String { share.principal }
        var name: String { share.displayName ?? AddressBookSharing.lastPart(share.principal) }
    }

    let book: AddressBookRecord
    private(set) var rows: [Row] = []
    private(set) var hasLoaded = false
    private(set) var failure: String?

    private var shares: [AddressBookShareRecord] = []
    private var problems: [ContactProblem] = []
    @ObservationIgnored private let store: MailStore
    @ObservationIgnored private let queue: MutationQueue?
    @ObservationIgnored private let drainer: OperationDrainer?

    /// - Parameter drainer: the login's own, which takes a refused change back.
    init(_ book: AddressBookRecord, store: MailStore, queue: MutationQueue?, drainer: OperationDrainer?) {
        self.book = book
        self.store = store
        self.queue = queue
        self.drainer = drainer
    }

    func observe() async {
        guard let id = book.id else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.observeShares(id) }
            group.addTask { await self.observeProblems(id) }
        }
    }

    private func observeShares(_ id: Int64) async {
        do {
            for try await shares in store.observeAddressBookShares(addressBookId: id) {
                self.shares = shares
                hasLoaded = true
                update()
            }
        } catch { Self.stopped(error) }
    }

    private func observeProblems(_ id: Int64) async {
        do {
            for try await operations in store.observePendingOperations(loginId: book.loginId) {
                problems = ContactProblem.all(in: operations).filter { $0.addressBookId == id && $0.sharee != nil }
                update()
            }
        } catch { Self.stopped(error) }
    }

    private static func stopped(_ error: any Error) {
        ContactsBrowser.logger.error(
            "share observation stopped: \(String(describing: type(of: error)), privacy: .public)")
    }

    private func update() {
        rows = shares.map { share in Row(share: share, problem: problems.first { $0.sharee == share.principal }) }
    }

    // MARK: - Changes

    func isShared(with sharee: ShareeSuggestion) -> Bool {
        let principal = AddressBookActions.principal(for: sharee)
        return shares.contains { Self.plain($0.principal) == Self.plain(principal) }
    }

    func share(with sharee: ShareeSuggestion) async {
        await run { try await AddressBookActions(self.book, self.store, $0).share(self.book, with: sharee) }
    }

    func setCanWrite(_ row: Row, _ canWrite: Bool) async {
        await run { try await $0.contacts.setAccess(row.share, canWrite: canWrite) }
    }

    func remove(_ row: Row) async { await run { try await $0.contacts.unshare(row.share) } }

    func discard(_ row: Row) async {
        guard let problem = row.problem else { return }
        guard let drainer else { return failure = AddressBookActions.message(for: AddressBookActions.Failure.noQueue) }
        await drainer.discard(operationId: problem.id)
    }

    private func run(_ change: (MutationQueue) async throws -> Void) async {
        failure = nil
        do {
            guard let queue else { throw AddressBookActions.Failure.noQueue }
            try await change(queue)
        } catch {
            failure = AddressBookActions.message(for: error)
        }
    }

    // MARK: - Text

    /// What a share is waiting for, or why it did not happen.
    static func note(_ row: Row) -> String? {
        if row.problem != nil { return String(localized: "Your server did not allow this.") }
        return switch row.share.pendingChange {
        case .saving: String(localized: "Waiting to be sent")
        case .removing: String(localized: "Waiting to be removed")
        case nil: nil
        }
    }

    /// `alice` of `principal:principals/users/alice`.
    nonisolated static func lastPart(_ principal: String) -> String {
        let last = principal.split(separator: "/").last.map(String.init) ?? principal
        return last.removingPercentEncoding ?? last
    }

    /// The server spells a group's name as in a form: a space is a plus.
    private static func plain(_ principal: String) -> String? {
        principal.replacingOccurrences(of: "+", with: "%20").removingPercentEncoding
    }
}

extension AddressBookActions {
    fileprivate init(_ book: AddressBookRecord, _ store: MailStore, _ queue: MutationQueue) {
        self.init(loginId: book.loginId, store: store, queue: queue)
    }
}

/// Shares one address book, and shows and ends what is shared. The people come from the `sharees` server
/// result: the sheet asks for it and reads the row the fetcher writes.
struct AddressBookShareSheet: View {
    let sessionId: String
    @State private var model: AddressBookSharing

    @Environment(AppSession.self) private var session
    @Environment(ContactsBrowser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme

    @State private var term = ""
    @State private var found: [ShareeSuggestion] = []
    /// The term ``found`` answers.
    @State private var answered: String?

    private static let listHeight: CGFloat = 200
    private static let shownRows = 5

    init(sessionId: String, model: AddressBookSharing) {
        self.sessionId = sessionId
        _model = State(initialValue: model)
    }

    var body: some View {
        CalendarManagementFrame(
            title: String(localized: "Share “\(model.book.displayName ?? String(localized: "Address book"))”"),
            width: 520
        ) {
            search
            Divider()
            shares
            if let failure = model.failure { CalendarFailureLine(text: failure) }
        } buttons: {
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .task { await model.observe() }
        .task(id: term) { await search(term) }
    }

    @ViewBuilder
    private var search: some View {
        TextField("Search for users or groups", text: $term).textFieldStyle(.roundedBorder)
        let offered = found.filter { !model.isShared(with: $0) }
        if !offered.isEmpty {
            list(offered) { sharee in
                CalendarPersonRow(
                    name: sharee.displayName,
                    detail: sharee.shareWith == sharee.displayName ? nil : sharee.shareWith,
                    kind: sharee.type == "group" ? .group : .user
                ) {
                    Button("Share") {
                        Task {
                            await model.share(with: sharee)
                            if model.failure == nil { term = "" }
                        }
                    }
                    .accessibilityLabel(Text("Share with \(sharee.displayName)"))
                }
            }
        } else if answered != nil, answered == term.trimmingCharacters(in: .whitespaces) {
            Text(found.isEmpty ? "Nobody found." : "Already shared with everybody found.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var shares: some View {
        if model.rows.isEmpty {
            Text(model.hasLoaded ? "Shared with nobody." : " ").font(.callout).foregroundStyle(.secondary)
        } else {
            Text("Shared with").font(.headline).accessibilityAddTraits(.isHeader)
            list(model.rows) { row($0) }
            Text("Who can edit can also add and delete contacts.").font(.caption).foregroundStyle(.secondary)
        }
    }

    /// As high as its rows, up to a few of them.
    @ViewBuilder
    private func list<Item: Identifiable>(_ items: [Item], @ViewBuilder row: @escaping (Item) -> some View) -> some View
    {
        let rows = VStack(spacing: theme.metrics.spacing.standard) { ForEach(items) { row($0) } }
        if items.count > Self.shownRows {
            ScrollView { rows }.frame(height: Self.listHeight)
        } else {
            rows
        }
    }

    private func row(_ row: AddressBookSharing.Row) -> some View {
        let isLeaving = row.share.pendingChange == .removing
        let note = AddressBookSharing.note(row)
        return CalendarPersonRow(name: row.name, detail: nil, kind: row.share.kind) {
            if let note {
                Text(verbatim: note).font(.caption).fixedSize()
                    .foregroundStyle(
                        row.problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.colors.error.element))
            }
            if row.problem != nil {
                Button("Discard") { Task { await model.discard(row) } }
                    .accessibilityLabel(Text("Discard the change for \(row.name)"))
            } else if !isLeaving {
                Toggle(
                    "Can edit",
                    isOn: Binding(
                        get: { row.share.canWrite }, set: { new in Task { await model.setCanWrite(row, new) } })
                )
                .toggleStyle(.switch).controlSize(.small).fixedSize()
                .accessibilityLabel(Text("\(row.name) can edit"))
                Button("Remove") { Task { await model.remove(row) } }
                    .accessibilityLabel(Text("Stop sharing with \(row.name)"))
            }
        }
    }

    /// Debounced like the web's search; the answer arrives as a `serverResult` row.
    private func search(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            (found, answered) = ([], nil)
            return
        }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        await session.engine.serverResults(sessionId: sessionId)?.request(kind: .sharees, key: trimmed)
        let loginName = session.accounts.first { $0.id == sessionId }?.loginName ?? ""
        do {
            for try await row in browser.store.observeServerResult(
                kind: ServerResultKind.sharees.rawValue, key: trimmed, loginId: model.book.loginId)
            {
                guard !Task.isCancelled else { return }
                guard let row, case .ready(let data)? = try? ServerResultPayload(payloadJSON: row.payloadJSON) else {
                    continue
                }
                found = ShareeSuggestion.suggestions(from: data, excluding: [], selfUserId: loginName)
                answered = trimmed
            }
        } catch {
            ContactsBrowser.logger.error(
                "sharee observation stopped: \(String(describing: type(of: error)), privacy: .public)")
        }
    }
}
