// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import GRDB
import Testing

@testable import NCMailStore

/// The store's half of ADR-0130: a server listing is written around what the queue holds, and
/// the queue rows are the ones the released app wrote.
@Suite("Queued settings in the store")
struct PendingSettingsTests {
    private static func seeded() async throws -> MailStore {
        let store = try MailStore.inMemory()
        try await Seed.base(store)
        try await store.replaceAliases(
            [
                AliasRecord(accountId: 1, remoteId: 31, email: "a@example.invalid", name: "A", signature: "old"),
                AliasRecord(accountId: 1, remoteId: 32, email: "b@example.invalid", name: "B"),
            ], accountId: 1)
        return store
    }

    @discardableResult
    private static func queue(
        _ store: MailStore, _ kind: String, _ payload: String, _ rows: [RowEffect] = []
    ) async throws -> Int64 {
        let ids = try await store.enqueue(
            [
                PendingOperationRecord(
                    kind: kind, accountId: 1, payloadJSON: payload, createdAt: 1_700_000_000, baseSyncedAt: 100)
            ],
            applying: [LocalEffect(messageIds: [], rows: rows)]
        )
        return try #require(ids.first)
    }

    private static let listed = [
        AliasRecord(accountId: 1, remoteId: 31, email: "server@example.invalid", name: "Server", signature: "server"),
        AliasRecord(accountId: 1, remoteId: 33, email: "c@example.invalid", name: "C"),
    ]

    @Test("a listing keeps the local id of an alias it already has")
    func aliasIdsAreStable() async throws {
        let store = try await Self.seeded()
        let id = try #require(try await store.alias(accountId: 1, remoteId: 31)?.id)
        try await store.replaceAliases(Self.listed, accountId: 1)

        let aliases = try await store.aliases(accountId: 1)
        #expect(aliases.map(\.remoteId) == [31, 33])
        #expect(aliases.first?.id == id)
        #expect(aliases.first?.signature == "server")
    }

    @Test("queued account changes, as 1.0.0 wrote them, survive a server write")
    func accountMask() async throws {
        let store = try await Self.seeded()
        try await Self.queue(
            store, "patchAccount",
            #"{"before":{"flags":{},"mailboxIds":[],"messageIds":[]},"erases":false,"flags":{},"intent":{"accountPatch":{"archiveMailboxId":4,"order":7,"searchBody":true},"accountPatchRemote":{"archiveMailboxId":920}}}"#
        )
        try await Self.queue(store, "setSignature", #"{"intent":{"text":"first"}}"#)
        // Clearing: the key is absent, and that is an intent too.
        try await Self.queue(store, "setSignature", #"{"intent":{}}"#)
        try await Self.queue(store, "setSignature", "not json")

        var write = Seed.account()
        write.name = "Server name"
        write.signature = "server"
        let row = try #require(try await store.upsert(accounts: [write]).first)
        #expect(row.name == "Server name")
        #expect(row.signature == nil)
        #expect(row.sortOrder == 7)
        #expect(row.searchBody)
        // The patch's own `archiveMailboxId` is a local id; the column holds the server's.
        #expect(row.archiveMailboxId == 920)
        #expect(try await store.account(id: 1) == row)
    }

    @Test("a queued sent-copy switch survives a server write that still has it on")
    func sentCopyMask() async throws {
        let store = try await Self.seeded()
        try await Self.queue(store, "patchAccount", #"{"intent":{"accountPatch":{"saveSentCopy":false}}}"#)

        let row = try #require(try await store.upsert(accounts: [Seed.account()]).first)
        #expect(!row.saveSentCopy)
    }

    @Test("queued alias changes are replayed on a listing")
    func aliasMask() async throws {
        let store = try await Self.seeded()
        try await Self.queue(
            store, "updateAlias", #"{"intent":{"targetRemoteId":31,"email":"mine@example.invalid","name":"Mine"}}"#)
        try await Self.queue(store, "deleteAlias", #"{"intent":{"targetRemoteId":33}}"#)
        // The row a 1.0.0 refresh had already removed comes back from the queue.
        try await Self.queue(
            store, "createAlias", #"{"intent":{"placeholder":-5,"email":"new@example.invalid","name":"New"}}"#)
        try await Self.queue(store, "setAliasSignature", #"{"intent":{"targetRemoteId":-5,"text":"new sig"}}"#)
        try await Self.queue(store, "setAliasSignature", #"{"intent":{"targetRemoteId":32,"text":"gone"}}"#)
        try await store.replaceAliases(Self.listed, accountId: 1)

        let aliases = try await store.aliases(accountId: 1)
        #expect(aliases.map(\.remoteId) == [-5, 31])
        #expect(aliases.first?.signature == "new sig")
        #expect(aliases.last?.email == "mine@example.invalid")
        #expect(aliases.last?.signature == "server")
    }

    @Test("a create that a listing beat keeps one alias, the user's row and its drafts")
    func createdAliasAlreadyListed() async throws {
        let store = try await Self.seeded()
        try await Self.queue(
            store, "createAlias", #"{"intent":{"placeholder":-5,"email":"new@example.invalid","name":"New"}}"#,
            [.upsertAlias(AliasRecord(accountId: 1, remoteId: -5, email: "new@example.invalid", name: "New"))])
        let save = try await Self.queue(
            store, "setAliasSignature",
            #"{"before":{"rows":{"alias":{"remoteId":-5}}},"intent":{"targetRemoteId":-5,"text":"sig"}}"#)
        let mine = try #require(try await store.alias(accountId: 1, remoteId: -5)?.id)
        try await store.replaceAliases(Self.listed, accountId: 1)
        try await store.finish(
            ids: [],
            applying: [LocalEffect(messageIds: [], rows: [.replaceAliasRemoteId(accountId: 1, from: -5, to: 33)])])

        #expect(try await store.aliases(accountId: 1).map(\.remoteId) == [31, 33])
        #expect(try await store.alias(accountId: 1, remoteId: 33)?.id == mine)
        let row = try #require(try await store.pendingOperations(accountId: 1).first { $0.id == save })
        #expect(!row.payloadJSON.contains("-5"))
    }

    @Test("settling a flag a newer row also sets moves it into that row's snapshot as a flag")
    func settledFlagYields() async throws {
        let store = try await Self.seeded()
        let account = try #require(try await store.account(id: 1))
        let record = String(decoding: try JSONEncoder().encode(account), as: UTF8.self)
        func payload(_ value: Bool) -> String {
            #"{"before":{"rows":{"account":\#(record)}},"intent":{"accountPatch":{"searchBody":\#(value)}}}"#
        }
        let older = try await Self.queue(
            store, "patchAccount", payload(true), [.setAccountColumns(accountId: 1, [.searchBody: .flag(true)])])
        let newer = try await Self.queue(
            store, "patchAccount", payload(false), [.setAccountColumns(accountId: 1, [.searchBody: .flag(false)])])
        try await store.finish(
            ids: [older],
            applying: [
                LocalEffect(messageIds: [], rows: [.setAccountColumns(accountId: 1, [.searchBody: .flag(true)])])
            ])

        #expect(try await store.account(id: 1)?.searchBody == false)
        struct Payload: Decodable {
            struct Before: Decodable { var rows: Rows }
            struct Rows: Decodable { var account: AccountRecord }
            var before: Before
        }
        let row = try #require(try await store.pendingOperations(accountId: 1).first { $0.id == newer })
        let snapshot = try JSONDecoder().decode(Payload.self, from: Data(row.payloadJSON.utf8)).before.rows.account
        #expect(snapshot.searchBody)
    }

    @Test("the save state reaches an observer as it changes")
    func observedSaveState() async throws {
        let store = try await Self.seeded()
        var seen: [SignatureSaveState] = []
        for try await state in store.observeSignatureSave(accountId: 1, aliasRemoteId: 31) {
            seen.append(state)
            switch seen.count {
            case 1:
                try await Self.queue(store, "setAliasSignature", #"{"intent":{"targetRemoteId":31,"text":"x"}}"#)
            case 2:
                let ids = try await store.pendingOperations(accountId: 1).compactMap(\.id)
                try await store.reschedule(ids: ids, attempts: 1, nextAttemptAt: nil, lastError: nil)
            case 3:
                let ids = try await store.pendingOperations(accountId: 1).compactMap(\.id)
                try await store.finish(
                    ids: ids,
                    applying: [
                        LocalEffect(
                            messageIds: [],
                            rows: [.settleSignature(accountId: 1, aliasRemoteId: 31, .failed(message: "no"))])
                    ])
            default:
                break
            }
            if seen.count == 4 { break }
        }
        #expect(seen == [.idle, .pending(isRetrying: false), .pending(isRetrying: true), .failed(message: "no")])
    }
}
