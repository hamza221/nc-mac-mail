// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// The outcomes shown under the Outbox list. A success times out; a failure stays until it is
/// dismissed or acted on, and a later success never pushes it off the screen.
nonisolated struct OutboxFeedback: Equatable {
    enum Action: Hashable, Sendable {
        case sendNow
        case copyToSent
        case delete

        var success: String {
            switch self {
            case .sendNow: String(localized: "Message sent")
            case .copyToSent: String(localized: "Message copied to \"Sent\" folder")
            case .delete: String(localized: "Message deleted")
            }
        }

        func failure(subject: String) -> String {
            switch self {
            case .sendNow: String(localized: "Could not send message “\(subject)”")
            case .copyToSent: String(localized: "Could not copy message “\(subject)” to \"Sent\" folder")
            case .delete: String(localized: "Could not delete message “\(subject)”")
            }
        }
    }

    struct Failure: Identifiable, Equatable {
        /// By the server's message id: the mirror rewrites its rows on every refresh, so a
        /// local id can belong to another message by the time the failure is acted on.
        struct ID: Hashable {
            let accountId: Int64
            let remoteId: Int64
            let action: Action

            init(_ action: Action, _ item: OutboxItem) {
                accountId = item.accountId
                remoteId = item.remoteId
                self.action = action
            }

            func names(_ item: OutboxItem) -> Bool {
                accountId == item.accountId && remoteId == item.remoteId
            }
        }

        let id: ID
        let subject: String

        var message: String { id.action.failure(subject: subject) }
    }

    struct Success: Identifiable, Equatable {
        /// Different for every success, so a repeated one gets its full time on screen.
        let id: Int
        let message: String
    }

    enum Recovery: Equatable {
        case retry(OutboxItem)
        case edit(OutboxItem)
    }

    private(set) var failures: [Failure] = []
    private(set) var success: Success?
    private var successCount = 0

    /// Trying again withdraws the failure it is trying again after.
    mutating func started(_ action: Action, on item: OutboxItem) {
        dismiss(Failure.ID(action, item))
    }

    mutating func succeeded(_ action: Action, on item: OutboxItem) {
        failures.removeAll { $0.id.names(item) }
        successCount += 1
        success = Success(id: successCount, message: action.success)
    }

    @discardableResult
    mutating func failed(_ action: Action, on item: OutboxItem) -> Failure {
        let failure = Failure(id: .init(action, item), subject: item.displaySubject)
        dismiss(failure.id)
        failures.append(failure)
        return failure
    }

    mutating func dismiss(_ id: Failure.ID) {
        failures.removeAll { $0.id == id }
    }

    mutating func clearSuccess() {
        success = nil
    }

    /// What can still be done about a failure, from the row as it is now: a refused send may
    /// have changed the row's status, and a message can leave the Outbox from elsewhere.
    static func recovery(for failure: Failure, in items: [OutboxItem]) -> Recovery? {
        guard let item = items.first(where: failure.id.names) else { return nil }
        switch failure.id.action {
        case .sendNow:
            if item.canSendNow { return .retry(item) }
            return item.canEdit ? .edit(item) : nil
        case .copyToSent: return item.canCopyToSent ? .retry(item) : nil
        case .delete: return .retry(item)
        }
    }
}
