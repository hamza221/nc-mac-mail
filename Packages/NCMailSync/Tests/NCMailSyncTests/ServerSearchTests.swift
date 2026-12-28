// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Testing

@testable import NCMailSync

/// The server's hits for a mailbox stage 1 has not finished (ADR-0160).
@Suite("Server search")
struct ServerSearchTests {
    private struct Setup {
        let store: MailStore
        let transport: FakeTransport
        let coordinator: MirrorCoordinator
        let mailbox: MailboxRecord
    }

    private static let query = SearchQuery(text: "hedgehog")

    private static func setUp(complete: Bool = false, pageSize: Int = 100) async throws -> Setup {
        let store = try MailStore.inMemory()
        let accountId = try await MirrorTest.mirroredAccount(store)
        let mailbox = try #require(
            try await store.upsert(
                mailboxes: [
                    MailboxWrite(
                        accountId: accountId, remoteId: Int64(try MirrorTest.recordedMailboxes().inbox),
                        name: "INBOX", displayName: "INBOX", isSubscribed: true)
                ],
                accountId: accountId
            ).first)
        try await store.setEnvelopeCursor(42, complete: complete, mailboxId: mailbox.id, lastSyncAt: 1)
        let transport = FakeTransport()
        let coordinator = MirrorCoordinator(
            store: store,
            client: try MirrorTest.client(transport),
            accountId: accountId,
            configuration: MirrorTest.configuration(envelopePageSize: pageSize)
        )
        return Setup(store: store, transport: transport, coordinator: coordinator, mailbox: mailbox)
    }

    @Test("hits are mirrored and the enumeration keeps its place")
    func hitsAreMirroredAndTheCursorStays() async throws {
        let setup = try await Self.setUp()
        await setup.transport.stub(MirrorTest.messagesRoute, with: try .fixture("messages-inbox-page1.json"))

        await setup.coordinator.searchServer(Self.query, mailboxId: setup.mailbox.id)

        let requests = await setup.transport.requests
        #expect(requests.count == 1)
        let url = try #require(requests.first?.url)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.first { $0.name == "filter" }?.value == Self.query.serverFilter)
        #expect(items.first { $0.name == "view" }?.value == "singleton")

        #expect(try await setup.store.counts().totalMessages == MirrorTest.recordedInbox().count)
        let mailbox = try #require(try await setup.store.mailbox(id: setup.mailbox.id))
        #expect(mailbox.envelopeCursor == 42)
        #expect(!mailbox.envelopesComplete)
    }

    @Test("full pages are followed with the cursor, until a short one")
    func fullPagesAreFollowed() async throws {
        let recorded = try MirrorTest.recordedInbox()
        let setup = try await Self.setUp(pageSize: recorded.count)
        await setup.transport.stubSequence(
            MirrorTest.messagesRoute,
            [try .fixture("messages-inbox-page1.json"), try .fixture("messages-inbox-page2.json")])

        await setup.coordinator.searchServer(Self.query, mailboxId: setup.mailbox.id)

        let urls = await setup.transport.requestURLs
        #expect(urls.count == 2)
        #expect(urls.last?.contains("cursor=\(recorded.oldestDateInt + 1)") == true)
        #expect(urls.allSatisfy { $0.contains("filter=") })
    }

    @Test("a mirrored mailbox, offline and a body search send nothing")
    func nothingIsSentWhenTheMirrorIsTheAnswer() async throws {
        let complete = try await Self.setUp(complete: true)
        await complete.coordinator.searchServer(Self.query, mailboxId: complete.mailbox.id)
        #expect(await complete.transport.requests.isEmpty)

        let body = try await Self.setUp()
        await body.coordinator.searchServer(
            SearchQuery(text: "", parameters: .init(body: "hedgehog")), mailboxId: body.mailbox.id)
        #expect(await body.transport.requests.isEmpty)

        let offline = try await Self.setUp()
        await offline.coordinator.apply(conditions: MirrorConditions(isOffline: true))
        await offline.coordinator.searchServer(Self.query, mailboxId: offline.mailbox.id)
        #expect(await offline.transport.requests.isEmpty)
    }

    @Test("a mailbox the server has not cached leaves the mirror as it was")
    func aRefusalChangesNothing() async throws {
        let setup = try await Self.setUp()
        await setup.transport.stub(MirrorTest.messagesRoute, with: .status(428))

        await setup.coordinator.searchServer(Self.query, mailboxId: setup.mailbox.id)

        #expect(await setup.transport.requests.count == 1)
        #expect(try await setup.store.counts().totalMessages == 0)
        #expect(try await setup.store.mailbox(id: setup.mailbox.id)?.envelopeCursor == 42)
    }

    /// The server answers a sync with everything newer than the oldest id claimed, in one
    /// response, so an old hit in the window would download the mailbox stage 1 is paging.
    @Test("a sync claims only what stage 1 has enumerated, not the hits below it", arguments: [true, false])
    func hitsStayOutOfTheSyncWindow(hasStarted: Bool) async throws {
        let rows = try Recorded.inbox()
        let seeded = try await SyncTest.seed(messages: rows)
        let oldestWalked = Recorded.dateInt(rows[4])
        try await seeded.store.setEnvelopeCursor(
            hasStarted ? oldestWalked + 1 : nil, complete: false, mailboxId: seeded.inboxId, lastSyncAt: 1)
        let walked = hasStarted ? rows.filter { Recorded.dateInt($0) >= oldestWalked } : []
        try #require(walked.count < rows.count)

        let transport = FakeTransport()
        let scheduler = try await SyncTest.scheduler(
            seeded, transport: transport, configuration: SyncTest.configuration(clock: TestClock()))
        await transport.stub(
            MirrorTest.syncRoute(mailboxId: seeded.inboxRemoteId),
            with: try Recorded.syncResponse(changed: walked, total: rows.count, unread: 23))
        await transport.stub(MirrorTest.messagesRoute(mailboxId: seeded.inboxRemoteId), with: try Recorded.page(rows))

        await scheduler.syncNow(mailboxId: seeded.inboxId)

        let claimed = try await transport.requests
            .filter { $0.url?.path.hasSuffix("/mailboxes/\(seeded.inboxRemoteId)/sync") == true }
            .map { request in
                let sent = try JSONSerialization.jsonObject(with: try #require(request.httpBody)) as? [String: Any]
                return Set((sent?["ids"] as? [NSNumber] ?? []).map(\.int64Value))
            }
        #expect(claimed == (hasStarted ? [Set(Recorded.ids(walked))] : []))
        #expect(try await seeded.store.counts().totalMessages == rows.count, "the hits stay in the mirror")
    }

    @Test("under oldest-first, stage 1 has enumerated everything up to its cursor")
    func walkedDatesFollowTheSortOrder() async throws {
        let mailbox = try await Self.setUp().mailbox
        var walking = mailbox
        walking.envelopeCursor = 42
        #expect(SyncScheduler.walkedDates(of: walking, sortOrder: .newest) == 41 ... .max)
        #expect(SyncScheduler.walkedDates(of: walking, sortOrder: .oldest) == .min...43)
    }
}
