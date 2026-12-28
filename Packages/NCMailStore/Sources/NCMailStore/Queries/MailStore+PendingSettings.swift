// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import GRDB
internal import Synchronization

/// When a server read of accounts or aliases began, from ``MailStore/settingsReadMark()``.
public struct SettingsReadMark: Sendable {
    let sequence: Int
}

/// Which account columns and aliases a queued change was last settled for, and when.
///
/// In memory: it only answers "did this change land while that request was in flight", and no
/// request outlives the process.
final class SettledSettings: Sendable {
    enum Target: Hashable {
        case account(Int64, AccountColumn)
        case alias(accountId: Int64, remoteId: Int64)
    }

    private struct State {
        var sequence = 0
        var settled: [Target: Int] = [:]
    }

    private let state = Mutex(State())

    var mark: SettingsReadMark { SettingsReadMark(sequence: state.withLock { $0.sequence }) }

    func note(_ targets: [Target]) {
        guard !targets.isEmpty else { return }
        state.withLock { state in
            state.sequence += 1
            for target in targets { state.settled[target] = state.sequence }
        }
    }

    func targets(since mark: SettingsReadMark) -> [Target] {
        state.withLock { state in state.settled.filter { $0.value > mark.sequence }.map(\.key) }
    }
}

// MARK: - Server reads against the queue

extension MailStore {
    /// Taken before a request for accounts or aliases is sent, and passed to
    /// ``upsert(accounts:readAt:)`` or ``replaceAliases(_:accountId:readAt:)`` with its answer.
    ///
    /// A queued change that settles while the request is in flight may not be in the answer:
    /// the queue row is gone, so nothing else would tell the store that the answer is older
    /// than what the mirror holds.
    public func settingsReadMark() -> SettingsReadMark {
        settledSettings.mark
    }

    /// Writes one account as the server described it, minus the columns the user's queued or
    /// just-settled changes own.
    static func upsertAccount(
        _ write: AccountWrite, settled: [SettledSettings.Target], in db: Database
    ) throws -> AccountRecord {
        let local = try AccountRecord.fetchOne(
            db,
            sql: "SELECT * FROM account WHERE serverURL = ? AND loginName = ? AND remoteId = ?",
            arguments: [write.serverURL, write.loginName, write.remoteId]
        )
        let row = try write.upsertAndFetch(db, as: AccountRecord.self)
        guard let local else { return row }

        var kept: [AccountColumn: ColumnValue] = [:]
        for case .account(local.id, let column) in settled { kept[column] = column.value(in: local) }
        for case .account(let columns) in try pendingSettings(accountId: local.id, in: db).map(\.change) {
            kept.merge(columns) { _, later in later }
        }
        guard !kept.isEmpty else { return row }
        try setAccountColumns(kept, accountId: local.id, in: db)
        return try AccountRecord.fetchOne(db, sql: "SELECT * FROM account WHERE id = ?", arguments: [local.id]) ?? row
    }

    /// The server's alias list with the user's queued and just-settled changes replayed on it.
    static func mergedAliases(
        _ listed: [AliasRecord], local: [Int64: AliasRecord], accountId: Int64,
        settled: [SettledSettings.Target], in db: Database
    ) throws -> [Int64: AliasRecord] {
        var rows: [Int64: AliasRecord] = [:]
        for alias in listed {
            var row = alias
            row.id = local[alias.remoteId]?.id
            row.accountId = accountId
            rows[alias.remoteId] = row
        }
        for case .alias(accountId, let remoteId) in settled {
            // Settled after the listing was requested: created, changed or deleted here, and
            // the listing cannot be trusted to know.
            guard let mine = local[remoteId] else {
                rows[remoteId] = nil
                continue
            }
            var row = rows[remoteId] ?? mine
            for column in AliasColumn.allCases { column.set(column.value(in: mine), in: &row) }
            rows[remoteId] = row
        }
        for (_, change) in try pendingSettings(accountId: accountId, in: db) {
            switch change {
            case .account:
                continue
            case .createAlias(let placeholder, let email, let name):
                var row = local[placeholder] ?? AliasRecord(accountId: accountId, remoteId: placeholder, email: email)
                row.email = email
                row.name = name
                rows[placeholder] = row
            case .alias(let target, let columns):
                let remoteId = try resolvedPlaceholder(target, family: "alias", in: db)
                guard var row = rows[remoteId] else { continue }
                for (column, value) in columns { column.set(value, in: &row) }
                rows[remoteId] = row
            case .deleteAlias(let target):
                rows[try resolvedPlaceholder(target, family: "alias", in: db)] = nil
            }
        }
        return rows
    }

    /// An account's queued account and alias changes, oldest first.
    static func pendingSettings(
        accountId: Int64, in db: Database
    ) throws -> [(row: PendingOperationRecord, change: SettingsChange)] {
        let kinds = SettingsChange.Kind.allCases.map(\.rawValue)
        let rows = try PendingOperationRecord.fetchAll(
            db,
            sql: """
                SELECT * FROM pendingOperation
                 WHERE accountId = ? AND kind IN \(databaseQuestionMarks(count: kinds.count))
                 ORDER BY id
                """,
            arguments: StatementArguments([accountId]) + StatementArguments(kinds)
        )
        return rows.compactMap { row in
            SettingsChange(kind: row.kind, payloadJSON: row.payloadJSON).map { (row, $0) }
        }
    }
}

// MARK: - Settling a queued change

extension MailStore {
    /// What settling a set of rows needs to know about them before they are deleted.
    static func settingsChanges(ids: [Int64], in db: Database) throws -> [(accountId: Int64, change: SettingsChange)] {
        try PendingOperationRecord.fetchAll(
            db,
            sql: """
                SELECT * FROM pendingOperation
                 WHERE id IN \(databaseQuestionMarks(count: ids.count)) AND accountId IS NOT NULL
                """,
            arguments: StatementArguments(ids)
        )
        .compactMap { row in
            guard let accountId = row.accountId else { return nil }
            return SettingsChange(kind: row.kind, payloadJSON: row.payloadJSON).map { (accountId, $0) }
        }
    }

    static func targets(
        of changes: [(accountId: Int64, change: SettingsChange)], in db: Database
    ) throws -> [SettledSettings.Target] {
        try changes.flatMap { accountId, change -> [SettledSettings.Target] in
            switch change {
            case .account(let columns):
                columns.keys.map { .account(accountId, $0) }
            case .createAlias(let id, _, _), .alias(let id, _), .deleteAlias(let id):
                [.alias(accountId: accountId, remoteId: try resolvedPlaceholder(id, family: "alias", in: db))]
            }
        }
    }

    /// Moves the columns a newer queued row also sets out of `effect` and into that row's
    /// `before`.
    ///
    /// The mirror shows the newest intent, so settling an older one must not overwrite it.
    /// But what the older one leaves on the server, or puts back, is what the newer one would
    /// have to return to.
    static func yieldingToNewerRows(_ effect: RowEffect, settling ids: [Int64], in db: Database) throws -> RowEffect {
        guard let oldest = ids.min() else { return effect }
        let settling = Set(ids)
        func newer(_ accountId: Int64) throws -> [(id: Int64, change: SettingsChange)] {
            try pendingSettings(accountId: accountId, in: db).compactMap { row, change in
                guard let id = row.id, id > oldest, !settling.contains(id) else { return nil }
                return (id, change)
            }
        }

        switch effect {
        case .setAccountColumns(let accountId, var values):
            for (id, change) in try newer(accountId) {
                guard case .account(let columns) = change else { continue }
                for column in columns.keys {
                    guard let value = values.removeValue(forKey: column) else { continue }
                    try setBefore("account", column.rawValue, to: value, operationId: id, in: db)
                }
            }
            return .setAccountColumns(accountId: accountId, values)
        case .setAliasColumns(let accountId, let target, var values):
            let remoteId = try resolvedPlaceholder(target, family: "alias", in: db)
            for (id, change) in try newer(accountId) {
                guard case .alias(let other, let columns) = change,
                    try resolvedPlaceholder(other, family: "alias", in: db) == remoteId
                else { continue }
                for column in columns.keys {
                    guard let value = values.removeValue(forKey: column) else { continue }
                    try setBefore("alias", column.rawValue, to: value, operationId: id, in: db)
                }
            }
            return .setAliasColumns(accountId: accountId, remoteId: remoteId, values)
        default:
            return effect
        }
    }

    /// Rewrites one field of a queued row's `before` snapshot. Only inside a snapshot that is
    /// there: a partial record would make the whole payload unreadable, and the save with it.
    private static func setBefore(
        _ record: String, _ field: String, to value: ColumnValue, operationId: Int64, in db: Database
    ) throws {
        let isFlag = if case .flag = value { true } else { false }
        let json: DatabaseValue =
            if case .flag(let flag) = value { (flag ? "true" : "false").databaseValue } else { value.databaseValue }
        try db.execute(
            sql: """
                UPDATE pendingOperation
                   SET payloadJSON = json_set(payloadJSON, ?, \(isFlag ? "json(?)" : "?"))
                 WHERE id = ? AND json_type(payloadJSON, ?) = 'object'
                """,
            arguments: ["$.before.rows.\(record).\(field)", json, operationId, "$.before.rows.\(record)"]
        )
    }
}

// MARK: - Column writes

extension ColumnValue {
    var databaseValue: DatabaseValue {
        switch self {
        case .text(let value): value.databaseValue
        case .integer(let value): value.databaseValue
        case .flag(let value): value.databaseValue
        case .null: .null
        }
    }
}

extension MailStore {
    /// The column names come from the enum, never from a payload.
    static func setAccountColumns(
        _ values: [AccountColumn: ColumnValue], accountId: Int64, in db: Database
    ) throws {
        for (column, value) in values {
            var value = value
            if column.namesMailbox, case .integer(let id) = value {
                value = .integer(try resolvedPlaceholder(id, family: "mailbox", in: db))
            }
            try db.execute(
                sql: "UPDATE account SET \(column.rawValue) = ? WHERE id = ?",
                arguments: [value.databaseValue, accountId]
            )
        }
    }

    static func setAliasColumns(
        _ values: [AliasColumn: ColumnValue], accountId: Int64, remoteId: Int64, in db: Database
    ) throws {
        let remoteId = try resolvedPlaceholder(remoteId, family: "alias", in: db)
        for (column, value) in values {
            try db.execute(
                sql: "UPDATE alias SET \(column.rawValue) = ? WHERE accountId = ? AND remoteId = ?",
                arguments: [value.databaseValue, accountId, remoteId]
            )
        }
    }
}

// MARK: - Placeholders (ADR-0081)

extension MailStore {
    /// The `meta` key a drained create records the server's id under.
    public static func placeholderKey(_ family: String, _ placeholder: Int64) -> String {
        "queue.placeholder.\(family).\(placeholder)"
    }

    /// The server's id for a placeholder whose create has drained; any other id as it is.
    static func resolvedPlaceholder(_ id: Int64, family: String, in db: Database) throws -> Int64 {
        guard id < 0 else { return id }
        let text = try String.fetchOne(
            db, sql: "SELECT value FROM meta WHERE key = ?", arguments: [placeholderKey(family, id)])
        return text.flatMap { Int64($0) } ?? id
    }

    /// Gives an alias placeholder the server's id, in its row and in every queued row that
    /// names it, so that a later save under the real id still merges with them.
    static func replaceAliasRemoteId(accountId: Int64, from: Int64, to: Int64, in db: Database) throws {
        let row = try Int64.fetchOne(
            db, sql: "SELECT id FROM alias WHERE accountId = ? AND remoteId = ?", arguments: [accountId, from])
        let listed = try Int64.fetchOne(
            db, sql: "SELECT id FROM alias WHERE accountId = ? AND remoteId = ?", arguments: [accountId, to])
        if let row {
            // A refresh can list the new alias before its create has answered. The row the
            // user has been working with stays, and drafts written from the other follow it.
            if let listed {
                try db.execute(sql: "UPDATE draft SET aliasId = ? WHERE aliasId = ?", arguments: [row, listed])
                try db.execute(sql: "DELETE FROM alias WHERE id = ?", arguments: [listed])
            }
            try db.execute(sql: "UPDATE alias SET remoteId = ? WHERE id = ?", arguments: [to, row])
        }
        for (pending, change) in try pendingSettings(accountId: accountId, in: db) {
            guard let id = pending.id else { continue }
            switch change {
            case .alias(from, _):
                try retarget(operationId: id, to: to, in: db)
            case .deleteAlias(from):
                try retarget(operationId: id, to: to, in: db)
                try db.execute(
                    sql: "DELETE FROM alias WHERE accountId = ? AND remoteId = ?", arguments: [accountId, to])
            default:
                continue
            }
        }
    }

    /// Points a queued alias row, and the snapshot it would restore, at the server's id.
    static func retarget(operationId: Int64, to remoteId: Int64, in db: Database) throws {
        try db.execute(
            sql: """
                UPDATE pendingOperation
                   SET payloadJSON = json_replace(
                       payloadJSON, '$.intent.targetRemoteId', ?, '$.before.rows.alias.remoteId', ?)
                 WHERE id = ?
                """,
            arguments: [remoteId, remoteId, operationId]
        )
    }
}
