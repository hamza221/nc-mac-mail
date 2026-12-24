// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// One column's value in a column-level settings write.
///
/// Flags are apart from integers because a value also goes back into a queued row's JSON,
/// where `1` does not decode as a `Bool`.
public enum ColumnValue: Sendable, Equatable {
    case text(String)
    case integer(Int64)
    case flag(Bool)
    case null

    init(_ text: String?) { self = text.map(ColumnValue.text) ?? .null }
    init(_ integer: Int64?) { self = integer.map(ColumnValue.integer) ?? .null }
    init(_ integer: Int?) { self = integer.map { .integer(Int64($0)) } ?? .null }
}

/// The columns of `account` the user can change through the operation queue. The raw value is
/// the column, which is also the property's key in an encoded ``AccountRecord``.
public enum AccountColumn: String, CaseIterable, Sendable {
    case signature, editorMode, sortOrder, showSubscribedOnly
    case draftsMailboxId, sentMailboxId, trashMailboxId, archiveMailboxId, snoozeMailboxId, junkMailboxId
    case signatureAboveQuote, trashRetentionDays, searchBody, classificationEnabled, imipCreate
    case saveSentCopy

    /// Whether the column holds a mailbox's server id, which may be a placeholder.
    var namesMailbox: Bool {
        switch self {
        case .draftsMailboxId, .sentMailboxId, .trashMailboxId, .archiveMailboxId, .snoozeMailboxId, .junkMailboxId:
            true
        default:
            false
        }
    }

    public func value(in account: AccountRecord) -> ColumnValue {
        switch self {
        case .signature: ColumnValue(account.signature)
        case .editorMode: ColumnValue(account.editorMode)
        case .sortOrder: ColumnValue(account.sortOrder)
        case .showSubscribedOnly: .flag(account.showSubscribedOnly)
        case .draftsMailboxId: ColumnValue(account.draftsMailboxId)
        case .sentMailboxId: ColumnValue(account.sentMailboxId)
        case .trashMailboxId: ColumnValue(account.trashMailboxId)
        case .archiveMailboxId: ColumnValue(account.archiveMailboxId)
        case .snoozeMailboxId: ColumnValue(account.snoozeMailboxId)
        case .junkMailboxId: ColumnValue(account.junkMailboxId)
        case .signatureAboveQuote: .flag(account.signatureAboveQuote)
        case .trashRetentionDays: ColumnValue(account.trashRetentionDays)
        case .searchBody: .flag(account.searchBody)
        case .classificationEnabled: .flag(account.classificationEnabled)
        case .imipCreate: .flag(account.imipCreate)
        case .saveSentCopy: .flag(account.saveSentCopy)
        }
    }
}

/// The columns of `alias` the user can change through the operation queue.
public enum AliasColumn: String, CaseIterable, Sendable {
    case email, name, signature

    public func value(in alias: AliasRecord) -> ColumnValue {
        switch self {
        case .email: .text(alias.email)
        case .name: ColumnValue(alias.name)
        case .signature: ColumnValue(alias.signature)
        }
    }

    func set(_ value: ColumnValue, in alias: inout AliasRecord) {
        let text: String? = if case .text(let text) = value { text } else { nil }
        switch self {
        case .email: alias.email = text ?? alias.email
        case .name: alias.name = text
        case .signature: alias.signature = text
        }
    }
}

/// What one queued account or alias row changes, column by column, read from the row itself.
///
/// The one translation from a queue row to columns: the optimistic write, the write-back on
/// success, the reversal and the masking of a server refresh all go through it, so none of
/// them can touch a column the row does not set. It lives here rather than beside the queue
/// because the masking has to happen inside the store's own transactions.
public enum SettingsChange: Sendable, Equatable {
    case account([AccountColumn: ColumnValue])
    case createAlias(placeholder: Int64, email: String, name: String?)
    /// `remoteId` may be a placeholder.
    case alias(remoteId: Int64, [AliasColumn: ColumnValue])
    case deleteAlias(remoteId: Int64)

    /// `OperationKind` raw values, spelled out because this module cannot see that type.
    enum Kind: String, CaseIterable {
        case patchAccount, setSignature, createAlias, updateAlias, deleteAlias, setAliasSignature
    }

    /// Nil for any other kind, and for a payload that cannot be read.
    public init?(kind: String, payloadJSON: String) {
        guard
            let kind = Kind(rawValue: kind),
            let intent = (try? JSONDecoder().decode(Payload.self, from: Data(payloadJSON.utf8)))?.intent
        else { return nil }
        switch kind {
        case .patchAccount:
            self = .account(intent.accountColumns)
        case .setSignature:
            self = .account([.signature: ColumnValue(intent.text)])
        case .createAlias:
            guard let placeholder = intent.placeholder else { return nil }
            self = .createAlias(placeholder: placeholder, email: intent.email ?? "", name: intent.name)
        case .updateAlias:
            guard let target = intent.targetRemoteId, let email = intent.email else { return nil }
            self = .alias(remoteId: target, [.email: .text(email), .name: ColumnValue(intent.name)])
        case .deleteAlias:
            guard let target = intent.targetRemoteId else { return nil }
            self = .deleteAlias(remoteId: target)
        case .setAliasSignature:
            guard let target = intent.targetRemoteId else { return nil }
            self = .alias(remoteId: target, [.signature: ColumnValue(intent.text)])
        }
    }

    /// The keys of the queue's payload this needs. Everything is optional: rows written by an
    /// earlier release must still read.
    private struct Payload: Decodable {
        var intent: Intent?
    }

    private struct Intent: Decodable {
        var targetRemoteId: Int64?
        var placeholder: Int64?
        var email: String?
        var name: String?
        var text: String?
        var accountPatch: Patch?
        /// The patch's special mailboxes as the server's ids, keyed by column.
        var accountPatchRemote: [String: Int64]?

        var accountColumns: [AccountColumn: ColumnValue] {
            var columns: [AccountColumn: ColumnValue] = [:]
            if let value = accountPatch?.editorMode { columns[.editorMode] = .text(value) }
            if let value = accountPatch?.order { columns[.sortOrder] = .integer(value) }
            if let value = accountPatch?.showSubscribedOnly { columns[.showSubscribedOnly] = .flag(value) }
            if let value = accountPatch?.signatureAboveQuote { columns[.signatureAboveQuote] = .flag(value) }
            if let value = accountPatch?.trashRetentionDays { columns[.trashRetentionDays] = .integer(value) }
            if let value = accountPatch?.searchBody { columns[.searchBody] = .flag(value) }
            if let value = accountPatch?.classificationEnabled { columns[.classificationEnabled] = .flag(value) }
            if let value = accountPatch?.imipCreate { columns[.imipCreate] = .flag(value) }
            if let value = accountPatch?.saveSentCopy { columns[.saveSentCopy] = .flag(value) }
            for (key, remoteId) in accountPatchRemote ?? [:] {
                guard let column = AccountColumn(rawValue: key), column.namesMailbox else { continue }
                columns[column] = .integer(remoteId)
            }
            return columns
        }
    }

    private struct Patch: Decodable {
        var editorMode: String?
        var order: Int64?
        var showSubscribedOnly: Bool?
        var signatureAboveQuote: Bool?
        var trashRetentionDays: Int64?
        var searchBody: Bool?
        var classificationEnabled: Bool?
        var imipCreate: Bool?
        var saveSentCopy: Bool?
    }
}
