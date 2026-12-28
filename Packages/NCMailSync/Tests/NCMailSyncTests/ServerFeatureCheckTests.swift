// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Testing

@testable import NCMailSync

@Suite("ServerFeatureCheck")
struct ServerFeatureCheckTests {
    private static let capabilities: RequestMatcher = .pathSuffix("/capabilities")
    private static let apps: RequestMatcher = .pathSuffix("/navigation/apps")

    private let base: ContactsHarness
    private let check: ServerFeatureCheck

    init() async throws {
        base = try await ContactsHarness()
        check = ServerFeatureCheck(
            store: base.store,
            client: MailClient(
                server: try #require(URL(string: "https://cloud.example.com")),
                credentials: BasicCredentials(loginName: "user", appPassword: "secret"),
                transport: base.transport, retryPolicy: .none, clientVersion: "test"),
            loginId: base.loginId,
            now: { Date(timeIntervalSince1970: 1_800_000_000) })
    }

    private func stubServer() async throws {
        await base.transport.stub(Self.capabilities, with: try .fixture("server-capabilities-ws46.json"))
        await base.transport.stub(Self.apps, with: try .fixture("server-apps-ws46.json"))
    }

    private func row() async throws -> ServerSnapshotRecord? {
        try await base.store.serverSnapshot(loginId: base.loginId)
    }

    @Test func aCheckIsOneRowThatFeaturesReadBack() async throws {
        try await stubServer()

        #expect(await check.check())

        let row = try #require(try await row())
        #expect(row.checkedAt == 1_800_000_000 && row.apps.contains("calendar"))
        let snapshot = try #require(row.snapshot)
        #expect(ServerFeature.appointments.isAvailable(on: snapshot))
        #expect(ServerFeature.teams.isAvailable(on: snapshot))
        #expect(!ServerFeature.talk.isAvailable(on: snapshot))
    }

    @Test func aFailedCheckKeepsTheRow() async throws {
        await base.transport.stubSequence(
            Self.capabilities, [try .fixture("server-capabilities-ws46.json"), .status(500)])
        try await stubServer()
        #expect(await check.check())
        let before = try await row()

        #expect(await !check.check())

        #expect(before != nil)
        #expect(try await row() == before)
    }

    /// Sign-in setup: the calendar's first pass asks for the snapshot and waits for it.
    @Test func aNewLoginIsCheckedOnceBeforeItsFirstAnswer() async throws {
        try await stubServer()

        #expect(await check.snapshot()?.version == ServerVersion(36))
        #expect(await check.snapshot() != nil)
        #expect(await base.transport.sendCount == 2)
    }

    @Test func withoutAnAnswerThereIsNoSnapshot() async throws {
        await base.transport.stub(.any, with: .status(500))
        #expect(await check.snapshot() == nil)
        #expect(try await row() == nil)
    }

    @Test func offlineAsksNothing() async throws {
        await check.apply(conditions: MirrorConditions(isOffline: true))
        #expect(await !check.check())
        #expect(await base.transport.sendCount == 0)
    }

    /// Launched offline: the launch check happens when the network is there, and once.
    @Test func reconnectingMakesUpForTheLaunchCheck() async throws {
        try await stubServer()
        await check.apply(conditions: MirrorConditions(isOffline: true))
        await check.start()
        #expect(await base.transport.sendCount == 0)

        await check.apply(conditions: MirrorConditions())
        for try await row in base.store.observeServerSnapshot(loginId: base.loginId) where row != nil { break }
        // Joins the check in flight, if it still is, so `isDue` is settled.
        _ = await check.snapshot()
        #expect(try await row() != nil)
    }

    @Test func aMissingRouteHidesItsFeatureUntilTheNextCheck() async throws {
        try await stubServer()
        #expect(await check.check())

        #expect(try await check.note(MailError.notFound, from: .proposals))
        #expect(try await check.note(MailError.server(status: 501, message: nil), from: .appointments))
        #expect(try await check.note(DAVError.collectionConflict(status: 405, message: nil), from: .delegation))
        #expect(try await !check.note(MailError.server(status: 500, message: nil), from: .savedSettings))
        #expect(try await !check.note(MailError.rateLimited(retryAfter: nil), from: .publicLinkEmail))

        let refused = try #require(await check.snapshot())
        #expect(refused.refused == [.proposals, .appointments, .delegation])
        #expect(!ServerFeature.proposals.isAvailable(on: refused))

        #expect(await check.check())
        #expect(await check.snapshot()?.refused.isEmpty == true)
    }
}
