// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import GRDB

/// Where the last save of one signature has got to.
public enum SignatureSaveState: Equatable, Sendable {
    /// Nothing saved from this Mac yet, or the last save was discarded.
    case idle
    /// Queued or being sent. `isRetrying` once the newest save has failed at least once.
    case pending(isRetrying: Bool)
    case saved
    /// The server refused it and the mirror is back to the signature before it. `message` is
    /// the queue's own wording, never the server's, so it carries nothing a user wrote.
    case failed(message: String?)
}

/// How a signature save ended, as ``RowEffect/settleSignature(accountId:aliasRemoteId:_:)``
/// records it.
public enum SignatureSaveOutcome: Codable, Equatable, Sendable {
    case saved
    case failed(message: String?)
}

extension MailStore {
    /// The save state of one signature, live. Survives a relaunch.
    ///
    /// - Parameter aliasRemoteId: nil for the account's own signature. A placeholder works,
    ///   before and after the server has named the alias.
    public func observeSignatureSave(accountId: Int64, aliasRemoteId: Int64?) -> StoreObservation<SignatureSaveState> {
        observation { db in
            try Self.signatureSaveState(accountId: accountId, aliasRemoteId: aliasRemoteId, in: db)
        }
    }

    private static func signatureSaveState(
        accountId: Int64, aliasRemoteId: Int64?, in db: Database
    ) throws -> SignatureSaveState {
        let target = try aliasRemoteId.map { try resolvedPlaceholder($0, family: "alias", in: db) }
        var newest: PendingOperationRecord?
        for (row, change) in try pendingSettings(accountId: accountId, in: db) {
            switch change {
            case .account(let columns) where target == nil && columns[.signature] != nil:
                newest = row
            case .alias(let id, let columns) where columns[.signature] != nil:
                if try resolvedPlaceholder(id, family: "alias", in: db) == target { newest = row }
            case .deleteAlias(let id):
                // The delete takes the queued save with it.
                if try resolvedPlaceholder(id, family: "alias", in: db) == target { newest = nil }
            default:
                continue
            }
        }
        if let newest { return .pending(isRetrying: newest.attempts > 0) }

        let text = try String.fetchOne(
            db, sql: "SELECT value FROM meta WHERE key = ?",
            arguments: [signatureSaveKey(accountId: accountId, aliasRemoteId: target)])
        guard let text, let outcome = try? JSONDecoder().decode(SignatureSaveOutcome.self, from: Data(text.utf8))
        else { return .idle }
        return switch outcome {
        case .saved: .saved
        case .failed(let message): .failed(message: message)
        }
    }

    /// Records how a save ended, or forgets the previous one when `outcome` is nil.
    static func settleSignature(
        accountId: Int64, aliasRemoteId: Int64?, _ outcome: SignatureSaveOutcome?, in db: Database
    ) throws {
        let target = try aliasRemoteId.map { try resolvedPlaceholder($0, family: "alias", in: db) }
        let key = signatureSaveKey(accountId: accountId, aliasRemoteId: target)
        guard let outcome else {
            try db.execute(sql: "DELETE FROM meta WHERE key = ?", arguments: [key])
            return
        }
        let value = String(decoding: try JSONEncoder().encode(outcome), as: UTF8.self)
        try MetaRecord(key: key, value: value).upsert(db)
    }

    private static func signatureSaveKey(accountId: Int64, aliasRemoteId: Int64?) -> String {
        "queue.signatureSave.\(accountId).\(aliasRemoteId.map(String.init) ?? "account")"
    }
}
