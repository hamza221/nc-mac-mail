// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Testing

@testable import NCMailSync

/// ADR-0130: a queued signature, account setting or alias edit is neither overwritten by a
/// refresh, nor dropped while it can still be sent, nor lost without a word.
@Suite("Queued signatures and account settings")
struct SignatureQueueTests {
    typealias Fixture = QueueV2Test.Fixture

    static let alias = QueueV2Test.aliasUpdated
    /// The id `alias-created.json` answers with.
    static let createdAlias: Int64 = 11
    static let signatureRoute = RequestMatcher.method("PUT") && RequestMatcher.pathSuffix("/signature")
    static let createAliasRoute = RequestMatcher.method("POST") && RequestMatcher.pathSuffix("/aliases")

    /// Answers through `base`, then runs `afterAnswer` before the caller sees the answer: the
    /// window in which something else can happen to the database.
    struct HookedTransport: MailTransport {
        let base: FakeTransport
        let afterAnswer: @Sendable (URLRequest) async throws -> Void

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let answer = try await base.send(request)
            try await afterAnswer(request)
            return answer
        }
    }

    private func signature(_ fixture: Fixture) async throws -> String? {
        try #require(try await fixture.store.account(id: fixture.accountId)).signature
    }

    private func alias(_ fixture: Fixture, _ remoteId: Int64 = alias) async throws -> AliasRecord {
        try #require(try await fixture.store.alias(accountId: fixture.accountId, remoteId: remoteId))
    }

    private func state(_ fixture: Fixture, alias: Int64? = nil) async throws -> SignatureSaveState {
        for try await state in fixture.store.observeSignatureSave(accountId: fixture.accountId, aliasRemoteId: alias) {
            return state
        }
        throw CancellationError()
    }

    /// The signatures sent, in order, as `account:text` or `alias id:text`.
    private func sentSignatures(_ fixture: Fixture) async throws -> [String] {
        try await fixture.transport.requests.filter { $0.url?.lastPathComponent == "signature" }.map { request in
            let parts = request.url?.pathComponents ?? []
            let target = parts.contains("aliases") ? parts[parts.count - 2] : "account"
            return "\(target):\(try QueueTest.body(request)["signature"] as? String ?? "null")"
        }
    }

    private func createAliasOffline(_ fixture: Fixture) async throws -> Int64 {
        try await fixture.queue.perform(
            .createAlias(email: "new@example.invalid", name: "New"), accountId: fixture.accountId)
        return try #require(
            try await fixture.store.aliases(accountId: fixture.accountId).first { $0.remoteId < 0 }
        ).remoteId
    }

    private func drainer(_ fixture: Fixture, transport: any MailTransport) throws -> OperationDrainer {
        OperationDrainer(
            store: fixture.store, client: try ServerStateTest.client(transport), accountId: fixture.accountId,
            configuration: fixture.configuration)
    }

    private func mirror(_ fixture: Fixture, transport: any MailTransport) throws -> ServerStateMirror {
        ServerStateMirror(
            store: fixture.store, client: try ServerStateTest.client(transport), identity: MailStoreFixtures.identity)
    }

    // MARK: - 1. Refresh against the queue

    @Test func aRefreshKeepsUnsentAccountSettingsAndAPlaceholderAlias() async throws {
        let fixture = try await QueueV2Test.make()
        let accountId = fixture.accountId
        let placeholder = try await createAliasOffline(fixture)
        try await fixture.queue.perform(.setSignature("Mine"), accountId: accountId)
        try await fixture.queue.perform(.patchAccount(AccountPatch(signatureAboveQuote: true)), accountId: accountId)
        try await fixture.queue.perform(
            .setAliasSignature(aliasRemoteId: placeholder, signature: "Alias mine"), accountId: accountId)
        let before = try await alias(fixture, placeholder)

        try await ServerStateTest.stubEverything(fixture.transport)
        try await mirror(fixture, transport: fixture.transport).refreshAccounts()

        let account = try #require(try await fixture.store.account(id: accountId))
        #expect(account.signature == "Mine")
        #expect(account.signatureAboveQuote)
        // Everything nobody edited is the server's.
        #expect(account.rawJSON != "{}")
        #expect(try await alias(fixture, placeholder) == before)
        // The recording does not list the seeded aliases, and nothing is queued for them.
        #expect(try await fixture.store.alias(accountId: accountId, remoteId: Self.alias) == nil)
    }

    @Test func aRefreshThatBeganBeforeTheSaveWasSentDoesNotBringTheOldTextBack() async throws {
        let fixture = try await QueueV2Test.make()
        try await ServerStateTest.stubEverything(fixture.transport)
        await fixture.transport.stub(Self.signatureRoute, with: .status(200))
        try await fixture.queue.perform(.setSignature("Mine"), accountId: fixture.accountId)

        let drainer = fixture.drainer
        let hooked = HookedTransport(base: fixture.transport) { _ in await drainer.drain() }
        try await mirror(fixture, transport: hooked).refreshAccounts()

        #expect(try await fixture.rows().isEmpty)
        #expect(try await signature(fixture) == "Mine")

        // The next one began after it, so the server is right again.
        try await mirror(fixture, transport: fixture.transport).refreshAccounts()
        #expect(try await signature(fixture) != "Mine")
    }

    @Test func anAliasCreatedWhileARefreshWasInFlightStays() async throws {
        let fixture = try await QueueV2Test.make()
        let placeholder = try await createAliasOffline(fixture)
        let localId = try await alias(fixture, placeholder).id
        try await ServerStateTest.stubEverything(fixture.transport)
        try await QueueV2Test.stubV2(fixture.transport)

        let drainer = fixture.drainer
        let hooked = HookedTransport(base: fixture.transport) { _ in await drainer.drain() }
        try await mirror(fixture, transport: hooked).refreshAccounts()

        #expect(try await fixture.rows().isEmpty)
        #expect(try await alias(fixture, Self.createdAlias).id == localId)
    }

    @Test func aSuccessWritesTheSentValueBack() async throws {
        let fixture = try await QueueV2Test.make()
        let accountId = fixture.accountId
        try await fixture.queue.perform(.setSignature("Mine"), accountId: accountId)
        try await fixture.queue.perform(
            .setAliasSignature(aliasRemoteId: Self.alias, signature: "Alias mine"), accountId: accountId)
        // What an older release's refresh left behind.
        try await fixture.store.finish(
            ids: [],
            applying: [
                LocalEffect(
                    messageIds: [],
                    rows: [
                        .setAccountColumns(accountId: accountId, [.signature: .text("Old")]),
                        .setAliasColumns(accountId: accountId, remoteId: Self.alias, [.signature: .text("Old")]),
                    ])
            ])
        await fixture.transport.stub(.any, with: .status(200))
        await fixture.drainer.drain()

        #expect(try await signature(fixture) == "Mine")
        #expect(try await alias(fixture).signature == "Alias mine")
    }

    // MARK: - 2. Placeholders

    @Test(arguments: [true, false])
    func aSignatureOnANewAliasWaitsForTheCreate(createIsInBackoff: Bool) async throws {
        let fixture = try await QueueV2Test.make()
        let placeholder = try await createAliasOffline(fixture)
        await fixture.transport.stubSequence(
            Self.createAliasRoute, [.status(500), try .fixture("alias-created.json")])
        await fixture.transport.stub(.any, with: .status(200))
        if createIsInBackoff { await fixture.drainer.drain() }
        try await fixture.queue.perform(
            .setAliasSignature(aliasRemoteId: placeholder, signature: "New sig"), accountId: fixture.accountId)
        await fixture.drainer.drain()

        #expect(try await fixture.rows().map(\.kind) == ["createAlias", "setAliasSignature"])
        #expect(try await fixture.rows().last?.attempts == 0)
        #expect(try await sentSignatures(fixture).isEmpty)
        #expect(try await state(fixture, alias: placeholder) == .pending(isRetrying: false))

        fixture.base.clock.advance(by: 10)
        await fixture.drainer.drain()

        #expect(try await fixture.rows().isEmpty)
        #expect(try await sentSignatures(fixture) == ["11:New sig"])
        #expect(try await alias(fixture, Self.createdAlias).signature == "New sig")
        // Under either name.
        #expect(try await state(fixture, alias: placeholder) == .saved)
        #expect(try await state(fixture, alias: Self.createdAlias) == .saved)
    }

    @Test func aSignatureWhoseCreateIsGoneIsReportedAsFailed() async throws {
        let fixture = try await QueueV2Test.make()
        let placeholder = try await createAliasOffline(fixture)
        try await fixture.queue.perform(
            .setAliasSignature(aliasRemoteId: placeholder, signature: "New sig"), accountId: fixture.accountId)
        await fixture.transport.stub(Self.createAliasRoute, with: .status(403))
        await fixture.drainer.drain()

        #expect(try await fixture.rows().isEmpty)
        #expect(try await sentSignatures(fixture).isEmpty)
        guard case .failed = try await state(fixture, alias: placeholder) else {
            Issue.record("not reported")
            return
        }
    }

    @Test func tagsTextBlocksAndQuickActionsWaitForTheirCreatesToo() async throws {
        let fixture = try await QueueV2Test.make()
        let accountId = fixture.accountId
        let message = fixture.base.messageIds[0]
        try await fixture.queue.perform(.createTag(displayName: "T", color: "#000000"), accountId: accountId)
        let tag = try #require(try await fixture.store.tags(accountId: accountId).first { $0.remoteId < 0 })
        try await fixture.queue.perform(
            .updateTag(tagRemoteId: tag.remoteId, displayName: "T2", color: "#ffffff"), accountId: accountId)
        try await fixture.queue.perform(
            .setTag(messageIds: [message], imapLabel: tag.imapLabel), accountId: accountId)
        try await fixture.queue.perform(.createTextBlock(title: "B", content: "b"), accountId: accountId)
        let block = try #require(
            try await fixture.store.textBlocks(loginId: fixture.loginId).first { $0.remoteId < 0 })
        try await fixture.queue.perform(
            .updateTextBlock(textBlockRemoteId: block.remoteId, title: "B2", content: "b2"), accountId: accountId)
        try await fixture.queue.perform(.createQuickAction(name: "Q"), accountId: accountId)
        let create = try #require(try await fixture.rows().last)
        let action = try #require(OperationPayload.decode(create.payloadJSON).intent?.placeholder)
        try await fixture.queue.perform(
            .updateQuickAction(quickActionRemoteId: action, name: "Q2"), accountId: accountId)

        let creates = RequestMatcher("a create") { request in
            request.httpMethod == "POST"
                && ["tags", "textBlocks", "quick-actions"].contains(request.url?.lastPathComponent ?? "")
        }
        // Three failures, then the real answers.
        await fixture.transport.stubSequence(
            creates,
            [
                .status(500), .status(500), .status(500), try .fixture("tag-created.json"),
                try .fixture("text-block-created.json"), try .fixture("quick-action-created.json"),
            ])
        try await QueueV2Test.stubV2(fixture.transport)
        await fixture.drainer.drain()

        #expect(try await fixture.rows().count == 7)
        #expect(await fixture.transport.sendCount == 3)
        #expect(try await fixture.store.message(id: message) != nil)

        fixture.base.clock.advance(by: 10)
        await fixture.drainer.drain()
        #expect(try await fixture.rows().isEmpty)
        let puts = await fixture.transport.requests.filter { $0.httpMethod == "PUT" }.compactMap(\.url?.path)
        #expect(puts.contains { $0.hasSuffix("/api/tags/13") })
        #expect(puts.contains { $0.contains("/messages/1/tags/") && !$0.contains("ncmail_pending") })
        #expect(puts.contains { $0.hasSuffix("/textBlocks/8") })
        #expect(puts.contains { $0.hasSuffix("/quick-actions/10") })
    }

    @Test func aTagWhoseCreateIsGoneIsDroppedWithoutTheMessage() async throws {
        let fixture = try await QueueV2Test.make()
        let message = fixture.base.messageIds[0]
        try await fixture.queue.perform(.createTag(displayName: "T", color: "#000000"), accountId: fixture.accountId)
        let tag = try #require(try await fixture.store.tags(accountId: fixture.accountId).first { $0.remoteId < 0 })
        try await fixture.queue.perform(
            .setTag(messageIds: [message], imapLabel: tag.imapLabel), accountId: fixture.accountId)
        await fixture.transport.stub(.any, with: .status(403))
        await fixture.drainer.drain()

        #expect(try await fixture.rows().isEmpty)
        #expect(await fixture.transport.sendCount == 1)
        #expect(try await fixture.store.message(id: message) != nil)
    }

    // MARK: - 3. Refusals

    @Test(arguments: [400, 403, 404, 409, 412, 413, 422])
    func aRefusedSignatureGoesBackAndIsReported(status: Int) async throws {
        let fixture = try await QueueV2Test.make()
        let accountId = fixture.accountId
        let recorder = Recorder()
        var configuration = fixture.configuration
        configuration.refreshAccount = { recorder.record($0) }
        let drainer = OperationDrainer(
            store: fixture.store, client: try MirrorTest.client(fixture.transport), accountId: accountId,
            configuration: configuration)
        await fixture.transport.stubSequence(Self.signatureRoute, [.status(200), .status(200), .status(status)])
        await fixture.transport.stub(.method("PATCH"), with: .status(500))
        try await fixture.queue.perform(.setSignature("Old"), accountId: accountId)
        try await fixture.queue.perform(
            .setAliasSignature(aliasRemoteId: Self.alias, signature: "Alias old"), accountId: accountId)
        await drainer.drain()

        try await fixture.queue.perform(.patchAccount(AccountPatch(signatureAboveQuote: true)), accountId: accountId)
        try await fixture.queue.perform(.setSignature("Refused secret"), accountId: accountId)
        try await fixture.queue.perform(
            .setAliasSignature(aliasRemoteId: Self.alias, signature: "Refused secret"), accountId: accountId)
        await drainer.drain()

        #expect(try await fixture.rows().map(\.kind) == ["patchAccount"])
        let account = try #require(try await fixture.store.account(id: accountId))
        #expect(account.signature == "Old")
        #expect(account.signatureAboveQuote)
        #expect(try await alias(fixture).signature == "Alias old")
        for target in [nil, Self.alias] {
            guard case .failed(let message?) = try await state(fixture, alias: target) else {
                Issue.record("not reported")
                continue
            }
            #expect(!message.contains("secret") && message.count < 80)
        }
        #expect(recorder.all == [accountId])
    }

    @Test func aServerErrorIsARefusalOnlyAtTheRetryLimit() async throws {
        let fixture = try await QueueV2Test.make()
        await fixture.transport.stub(Self.signatureRoute, with: .status(500))
        try await fixture.queue.perform(.setSignature("Mine"), accountId: fixture.accountId)
        #expect(try await state(fixture) == .pending(isRetrying: false))
        for _ in 1..<fixture.configuration.visibleAfterAttempts {
            await fixture.drainer.drain()
            #expect(try await state(fixture) == .pending(isRetrying: true))
            #expect(try await signature(fixture) == "Mine")
            fixture.base.clock.advance(by: 700)
        }
        await fixture.drainer.drain()

        #expect(try await fixture.rows().isEmpty)
        #expect(try await signature(fixture) == nil)
        guard case .failed = try await state(fixture) else {
            Issue.record("not reported")
            return
        }
    }

    @Test func aNewerSaveGetsItsOwnRetries() async throws {
        let fixture = try await QueueV2Test.make()
        await fixture.transport.stub(Self.signatureRoute, with: .status(500))
        try await fixture.queue.perform(.setSignature("Too big"), accountId: fixture.accountId)
        for _ in 0..<4 {
            await fixture.drainer.drain()
            fixture.base.clock.advance(by: 700)
        }
        try await fixture.queue.perform(.setSignature("Small"), accountId: fixture.accountId)
        #expect(try await state(fixture) == .pending(isRetrying: false))
        await fixture.drainer.drain()

        #expect(try await state(fixture) == .pending(isRetrying: true))
        #expect(try await signature(fixture) == "Small")
    }

    @Test(arguments: [401, 429, 502, 503])
    func aPassingFaultKeepsTheSave(status: Int) async throws {
        let fixture = try await QueueV2Test.make()
        await fixture.transport.stub(Self.signatureRoute, with: .status(status))
        try await fixture.queue.perform(.setSignature("Mine"), accountId: fixture.accountId)
        for _ in 0..<7 {
            await fixture.drainer.drain()
            fixture.base.clock.advance(by: 700)
        }

        #expect(try await fixture.rows().count == 1)
        #expect(try await signature(fixture) == "Mine")
        #expect(try await state(fixture) == .pending(isRetrying: status == 502))
    }

    @Test func aSaveMadeWhileAnOlderOneIsRefusedSurvivesAndRevertsPastIt() async throws {
        let fixture = try await QueueV2Test.make()
        let accountId = fixture.accountId
        let queue = fixture.queue
        await fixture.transport.stub(Self.signatureRoute, with: .status(422))
        try await fixture.queue.perform(.setSignature("Old"), accountId: accountId)
        let hooked = HookedTransport(base: fixture.transport) { _ in
            try await queue.perform(.setSignature("Newer"), accountId: accountId)
        }
        try await drainer(fixture, transport: hooked).drain()

        #expect(try await signature(fixture) == "Newer")
        #expect(try await state(fixture) == .pending(isRetrying: false))

        // Refused as well: back to what there was before the first, not to the refused text.
        await fixture.drainer.drain()
        #expect(try await signature(fixture) == nil)
    }

    @Test func aSaveMadeWhileAnOlderOneIsSentIsNotOverwrittenByIt() async throws {
        let fixture = try await QueueV2Test.make()
        let accountId = fixture.accountId
        let queue = fixture.queue
        await fixture.transport.stubSequence(Self.signatureRoute, [.status(200), .status(422)])
        try await fixture.queue.perform(.setSignature("First"), accountId: accountId)
        let hooked = HookedTransport(base: fixture.transport) { _ in
            try await queue.perform(.setSignature("Second"), accountId: accountId)
        }
        try await drainer(fixture, transport: hooked).drain()
        #expect(try await signature(fixture) == "Second")
        #expect(try await state(fixture) == .pending(isRetrying: false))

        await fixture.drainer.drain()
        #expect(try await signature(fixture) == "First")
    }

    // MARK: - 4. Merging

    @Test func aliasSignaturesMergeAcrossAnUpdate() async throws {
        let fixture = try await QueueV2Test.make()
        let accountId = fixture.accountId
        try await fixture.queue.perform(
            .setAliasSignature(aliasRemoteId: Self.alias, signature: "A"), accountId: accountId)
        try await fixture.queue.perform(
            .updateAlias(aliasRemoteId: Self.alias, email: "x@example.invalid", name: "X"), accountId: accountId)
        try await fixture.queue.perform(
            .setAliasSignature(aliasRemoteId: Self.alias, signature: "B"), accountId: accountId)
        await fixture.transport.stubSequence(Self.signatureRoute, [.status(500), .status(200)])
        try await QueueV2Test.stubV2(fixture.transport)
        await fixture.drainer.drain()
        fixture.base.clock.advance(by: 10)
        await fixture.drainer.drain()

        #expect(try await fixture.rows().isEmpty)
        #expect(try await sentSignatures(fixture) == ["31:B", "31:B"])
        #expect(try await alias(fixture).signature == "B")
        #expect(try await alias(fixture).name == "X")
    }

    @Test func aDeleteAbsorbsBothAndItsDiscardRestoresTheAlias() async throws {
        let fixture = try await QueueV2Test.make()
        let accountId = fixture.accountId
        let before = try await alias(fixture)
        try await fixture.queue.perform(
            .setAliasSignature(aliasRemoteId: Self.alias, signature: "A"), accountId: accountId)
        try await fixture.queue.perform(
            .updateAlias(aliasRemoteId: Self.alias, email: "x@example.invalid", name: "X"), accountId: accountId)
        try await fixture.queue.perform(.deleteAlias(aliasRemoteId: Self.alias), accountId: accountId)
        let work = OperationCollapse.collapse(try await fixture.rows())
        #expect(work.map(\.kind) == [.deleteAlias])
        #expect(work.first?.absorbedIds.count == 3)

        await fixture.drainer.discardAll()
        var restored = try await alias(fixture)
        restored.id = before.id
        #expect(restored == before)
    }

    // MARK: - 5. Resolved placeholders

    @Test func aSaveUnderAResolvedPlaceholderWritesTheRealAlias() async throws {
        let fixture = try await QueueV2Test.make()
        let placeholder = try await createAliasOffline(fixture)
        let localId = try await alias(fixture, placeholder).id
        try await QueueV2Test.stubV2(fixture.transport)
        await fixture.drainer.drain()

        try await fixture.queue.perform(
            .setAliasSignature(aliasRemoteId: placeholder, signature: "Late"), accountId: fixture.accountId)
        #expect(try await alias(fixture, Self.createdAlias).signature == "Late")
        #expect(try await alias(fixture, Self.createdAlias).id == localId)
        #expect(try await state(fixture, alias: Self.createdAlias) == .pending(isRetrying: false))
        await fixture.drainer.drain()
        #expect(try await sentSignatures(fixture) == ["11:Late"])
    }

    @Test func savesUnderThePlaceholderAndTheRealIdMerge() async throws {
        let fixture = try await QueueV2Test.make()
        let accountId = fixture.accountId
        let placeholder = try await createAliasOffline(fixture)
        try await fixture.queue.perform(
            .setAliasSignature(aliasRemoteId: placeholder, signature: "A"), accountId: accountId)
        await fixture.transport.stubSequence(Self.signatureRoute, [.status(500), .status(200)])
        try await QueueV2Test.stubV2(fixture.transport)
        await fixture.drainer.drain()
        try await fixture.queue.perform(
            .setAliasSignature(aliasRemoteId: Self.createdAlias, signature: "B"), accountId: accountId)

        #expect(OperationCollapse.collapse(try await fixture.rows()).count == 1)
        fixture.base.clock.advance(by: 10)
        await fixture.drainer.drain()
        #expect(try await sentSignatures(fixture) == ["11:A", "11:B"])
        #expect(try await alias(fixture, Self.createdAlias).signature == "B")
    }

    // MARK: - 7 and 8. Columns

    @Test func discardingOneChangeLeavesTheOthersColumns() async throws {
        let fixture = try await QueueV2Test.make()
        let accountId = fixture.accountId
        try await fixture.queue.perform(.patchAccount(AccountPatch(searchBody: true)), accountId: accountId)
        try await fixture.queue.perform(.setSignature("Mine"), accountId: accountId)
        try await fixture.queue.perform(
            .updateAlias(aliasRemoteId: Self.alias, email: "x@example.invalid", name: "X"), accountId: accountId)
        try await fixture.queue.perform(
            .setAliasSignature(aliasRemoteId: Self.alias, signature: "Alias mine"), accountId: accountId)
        for row in try await fixture.rows() where row.kind == "patchAccount" || row.kind == "updateAlias" {
            await fixture.drainer.discard(operationId: try #require(row.id))
        }

        let account = try #require(try await fixture.store.account(id: accountId))
        #expect(account.signature == "Mine")
        #expect(!account.searchBody)
        #expect(try await alias(fixture).signature == "Alias mine")
        #expect(try await alias(fixture).name == "A")

        await fixture.drainer.discardAll()
        #expect(try await signature(fixture) == nil)
        #expect(try await alias(fixture).signature == nil)
        #expect(try await state(fixture) == .idle)
    }

    @Test func simultaneousSavesOfDifferentSettingsBothStick() async throws {
        for round in 0..<20 {
            let fixture = try await QueueV2Test.make()
            let other = MutationQueue(store: fixture.store, drainer: nil, configuration: fixture.configuration)
            async let first: Void = fixture.queue.perform(.setSignature("S\(round)"), accountId: fixture.accountId)
            async let second: Void = other.perform(
                .patchAccount(AccountPatch(signatureAboveQuote: true)), accountId: fixture.accountId)
            _ = try await (first, second)
            let account = try #require(try await fixture.store.account(id: fixture.accountId))
            #expect(account.signature == "S\(round)" && account.signatureAboveQuote)
        }
    }

    // MARK: - Save state

    @Test func theSaveStateFollowsASave() async throws {
        let fixture = try await QueueV2Test.make()
        let accountId = fixture.accountId
        await fixture.transport.stubSequence(
            Self.signatureRoute, [.status(502), .status(200), .status(413), .status(200)])

        #expect(try await state(fixture) == .idle)
        try await fixture.queue.perform(.setSignature("One"), accountId: accountId)
        #expect(try await state(fixture) == .pending(isRetrying: false))
        await fixture.drainer.drain()
        #expect(try await state(fixture) == .pending(isRetrying: true))
        fixture.base.clock.advance(by: 10)
        await fixture.drainer.drain()
        #expect(try await state(fixture) == .saved)
        #expect(try await state(fixture, alias: Self.alias) == .idle)

        try await fixture.queue.perform(.setSignature("Two"), accountId: accountId)
        #expect(try await state(fixture) == .pending(isRetrying: false))
        await fixture.drainer.drain()
        #expect(try await state(fixture) == .failed(message: "The signature is too large for the server."))
        #expect(try await signature(fixture) == "One")

        try await fixture.queue.perform(.setSignature(nil), accountId: accountId)
        #expect(try await state(fixture) == .pending(isRetrying: false))
        await fixture.drainer.drain()
        #expect(try await state(fixture) == .saved)
        #expect(try await signature(fixture) == nil)
    }
}
