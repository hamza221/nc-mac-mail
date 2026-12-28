// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import NCMailSync
import NextcloudUI
import OSLog
import SwiftUI

/// The Outbox list (§4.9) over mirrored `outboxMessage` rows. The rows are WS-21's mirror
/// of `GET /api/outbox`; every action goes through the account's `OutboxSender`, which asks
/// the mirror to re-read afterwards, so the list changes because the rows did.
@MainActor
@Observable
final class OutboxListModel {
    enum Phase: Equatable {
        case loading
        case loaded
        case failed
    }

    private(set) var items: [OutboxItem] = []
    private(set) var phase: Phase = .loading
    /// What became of the actions taken here ("Message sent", "Could not delete message …").
    var feedback = OutboxFeedback()

    @ObservationIgnored private var rows: [OutboxMessageRecord] = []
    /// Accounts whose "Save a copy of sent messages" is off: their sent-copy failures offer
    /// no Copy to Sent. Observed alongside the rows, so flipping the switch updates the menu.
    @ObservationIgnored private var withoutSentCopy: Set<Int64> = []
    private let session: AppSession
    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "outbox")

    init(session: AppSession) {
        self.session = session
    }

    func start() async {
        // The accounts side runs beside the rows and ends with them: `start` is the view's
        // `.task`, cancelled when the list goes away.
        let accounts = Task { await observeAccounts() }
        defer { accounts.cancel() }
        do {
            for try await rows in session.store.observeOutboxMessages() {
                self.rows = rows
                rebuild()
                phase = .loaded
            }
        } catch is CancellationError {
        } catch {
            Self.logger.error("outbox observation failed: \(String(describing: error), privacy: .public)")
            phase = .failed
        }
    }

    private func observeAccounts() async {
        do {
            for try await accounts in session.store.observeAccounts() {
                withoutSentCopy = Set(accounts.filter { !$0.saveSentCopy }.map(\.id))
                rebuild()
            }
        } catch is CancellationError {
        } catch {
            Self.logger.error("outbox account observation failed: \(String(describing: error), privacy: .public)")
            phase = .failed
        }
    }

    private func rebuild() {
        items = Self.items(rows, accountsWithoutSentCopy: withoutSentCopy)
    }

    nonisolated static func items(
        _ rows: [OutboxMessageRecord], accountsWithoutSentCopy: Set<Int64>
    ) -> [OutboxItem] {
        rows.map { OutboxItem($0, savesSentCopy: !accountsWithoutSentCopy.contains($0.accountId)) }
    }

    /// Announced here, once per outcome: the strip that shows it is not where the focus is.
    func perform(_ action: OutboxFeedback.Action, on item: OutboxItem) async {
        feedback.started(action, on: item)
        guard let outbox = session.engine.outbox(accountId: item.accountId) else {
            announce(feedback.failed(action, on: item))
            return
        }
        do {
            switch action {
            case .sendNow: try await outbox.sendNow(outboxId: item.id)
            case .copyToSent: try await outbox.copyToSent(outboxId: item.id)
            case .delete: try await outbox.deleteOutbox(outboxId: item.id)
            }
            feedback.succeeded(action, on: item)
            Announcer.announce(action.success)
        } catch {
            Self.logger.error("outbox action failed: \(String(describing: error), privacy: .public)")
            announce(feedback.failed(action, on: item))
        }
    }

    private func announce(_ failure: OutboxFeedback.Failure) {
        Announcer.announce(failure.message, urgent: true)
    }
}

struct OutboxView: View {
    let session: AppSession

    @State private var model: OutboxListModel
    @State private var selection: Int64?
    @Environment(\.openComposer) private var openComposer
    @Environment(\.ncTheme) private var theme

    init(session: AppSession) {
        self.session = session
        _model = State(initialValue: OutboxListModel(session: session))
    }

    var body: some View {
        content
            .task { await model.start() }
            .safeAreaInset(edge: .bottom) { feedback }
            .navigationTitle("Outbox")
    }

    @ViewBuilder
    private var feedback: some View {
        if model.feedback.success != nil || !model.feedback.failures.isEmpty {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
                ForEach(model.feedback.failures) { failure in row(failure) }
                if let success = model.feedback.success {
                    Text(verbatim: success.message)
                        .frame(maxWidth: .infinity)
                        .task(id: success.id) {
                            do { try await Task.sleep(for: .seconds(4)) } catch { return }
                            model.feedback.clearSuccess()
                        }
                }
            }
            .font(.callout)
            .padding(theme.metrics.spacing.standard)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
    }

    private func row(_ failure: OutboxFeedback.Failure) -> some View {
        HStack(spacing: theme.metrics.spacing.standard) {
            MailSymbol.warning.view(size: .small, label: .decorative)
                .foregroundStyle(theme.colors.error.element)
            Text(verbatim: failure.message)
                .foregroundStyle(theme.colors.error.element)
            Spacer()
            switch OutboxFeedback.recovery(for: failure, in: model.items) {
            case .retry(let item):
                Button("Try again") { Task { await model.perform(failure.id.action, on: item) } }
                    .accessibilityLabel(Text("Try again: \(failure.message)"))
            case .edit(let item):
                Button("Edit message") {
                    model.feedback.dismiss(failure.id)
                    openComposer(.outbox(outboxId: item.id))
                }
                .accessibilityLabel(Text("Edit message “\(failure.subject)”"))
            case nil:
                EmptyView()
            }
            Button("Dismiss") { model.feedback.dismiss(failure.id) }
                .accessibilityLabel(Text("Dismiss: \(failure.message)"))
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            ContentUnavailableView {
                Label {
                    Text("Could not open outbox")
                } icon: {
                    MailSymbol.sent.view(size: .large, label: .decorative)
                }
            }
        case .loaded where model.items.isEmpty:
            ContentUnavailableView {
                Label {
                    Text("No messages in this folder")
                } icon: {
                    MailSymbol.sent.view(size: .large, label: .decorative)
                }
            } description: {
                Text("Pending or not sent messages will show up here")
            }
        case .loaded:
            List(selection: $selection) {
                ForEach(model.items) { item in
                    OutboxRow(item: item)
                        .tag(item.id)
                        .contextMenu { menu(for: item) }
                }
            }
            .contextMenu(forSelectionType: Int64.self) { _ in
            } primaryAction: { ids in
                guard let id = ids.first, let item = model.items.first(where: { $0.id == id }), item.canEdit else {
                    return
                }
                openComposer(.outbox(outboxId: item.id))
            }
        }
    }

    @ViewBuilder
    private func menu(for item: OutboxItem) -> some View {
        if item.canEdit {
            Button("Edit message") { openComposer(.outbox(outboxId: item.id)) }
        }
        if item.canSendNow {
            Button("Send now") { Task { await model.perform(.sendNow, on: item) } }
        }
        if item.canCopyToSent {
            Button("Copy to \"Sent\" Folder") { Task { await model.perform(.copyToSent, on: item) } }
        }
        Divider()
        Button("Delete", role: .destructive) { Task { await model.perform(.delete, on: item) } }
    }
}

private struct OutboxRow: View {
    let item: OutboxItem
    @Environment(\.ncTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: theme.metrics.spacing.standard) {
            NCAvatar(
                displayName: item.recipients.first.map { $0.label ?? $0.email } ?? "?",
                size: .medium,
                label: .decorative
            )
            VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
                Text(verbatim: item.recipientLine)
                    .font(.headline)
                    .lineLimit(1)
                Text(verbatim: item.displaySubject)
                    .lineLimit(1)
                detail
                    .font(.caption)
            }
        }
        .padding(.vertical, theme.metrics.spacing.tight)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var detail: some View {
        switch item.status {
        case .sentCopyFailed:
            Text("Could not copy to \"Sent\" folder").foregroundStyle(theme.colors.error.element)
        case .serverError:
            Text("Mail server error").foregroundStyle(theme.colors.error.element)
        case .notSent:
            Text("Message could not be sent").foregroundStyle(theme.colors.error.element)
        case .pending:
            if let sendAt = item.sendAt {
                Text(sendAt, format: .relative(presentation: .named)).foregroundStyle(.secondary)
            }
        }
    }
}
