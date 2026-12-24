// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Testing

@testable import NCMailSync

/// Contact and calendar writes belong to the login (ADR-0149) and are sent by the drainer of
/// its first mail account until it has its own (ADR-0181).
@Suite("The login's queue rows")
struct LoginQueueTests {
    private static let href = "/remote.php/dav/calendars/alice/personal/a.ics"

    private func queueCalendarPut(_ fixture: QueueV2Test.Fixture) async throws {
        try await fixture.queue.perform(
            .calendarPut(QueueV2Test.davPayload(fixture.loginId, href: Self.href, body: "BEGIN:VCALENDAR")),
            loginId: fixture.loginId)
    }

    /// A second mail account of the same login, with a drainer of its own.
    private func secondAccount(_ fixture: QueueV2Test.Fixture) async throws -> (id: Int64, drainer: OperationDrainer) {
        let accounts = try await fixture.store.upsert(accounts: [
            AccountWrite(
                identity: MailStoreFixtures.identity, remoteId: 77, name: "Second", emailAddress: "two@example.invalid")
        ])
        let id = try #require(accounts.first).id
        return (
            id,
            OperationDrainer(
                store: fixture.store, client: try MirrorTest.client(fixture.transport), accountId: id,
                configuration: fixture.configuration)
        )
    }

    @Test func aCalendarWriteIsTheLoginsAndGoesOutOnce() async throws {
        let fixture = try await QueueV2Test.make()
        let second = try await secondAccount(fixture)
        try await queueCalendarPut(fixture)
        #expect(try await fixture.store.pendingOperations(loginId: fixture.loginId).map(\.accountId) == [nil])
        #expect(try await fixture.store.pendingOperations(accountId: fixture.accountId).isEmpty)

        await second.drainer.drain()
        #expect(await fixture.dav.sent.isEmpty)
        #expect(await fixture.drainer.summary().queued == 1)

        await fixture.drainer.drain()
        #expect(await fixture.dav.sent.map(\.payload.href) == [Self.href])
        #expect(try await fixture.queue.pendingDAVWrites(loginId: fixture.loginId).isEmpty)
    }

    /// The loss ADR-0149 is about: the waiting edit used to go with the mail account.
    @Test func removingTheFirstAccountHandsTheWaitingEditToTheNext() async throws {
        let fixture = try await QueueV2Test.make()
        let second = try await secondAccount(fixture)
        try await queueCalendarPut(fixture)

        try await fixture.store.deleteAccount(id: fixture.accountId)
        #expect(try await fixture.queue.pendingDAVWrites(loginId: fixture.loginId).count == 1)
        await second.drainer.drain()

        #expect(await fixture.dav.sent.map(\.payload.href) == [Self.href])
        #expect(try await fixture.store.pendingOperations(loginId: fixture.loginId).isEmpty)
    }
}
