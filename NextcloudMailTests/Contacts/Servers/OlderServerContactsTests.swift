// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// What Contacts shows on the servers people have: an old one with nothing but CardDAV, and one with every
/// app. As for the calendar (`OlderServerHostedTests`), the mirror holds what a sync leaves there, with rows
/// from better days on the small server: an app that was removed must not show through them.
@Suite("Contacts on older and smaller servers", .serialized)
@MainActor
struct OlderServerContactsTests {
    enum Server: CaseIterable, CustomTestStringConvertible {
        case plain
        case everything

        var testDescription: String { self == .plain ? "31 without the apps" : "35 with every app" }

        /// As the two test servers answered.
        var snapshot: (version: String, apps: [String], capabilities: String) {
            switch self {
            case .plain: ("31.0.14", ["dashboard", "files", "photos", "activity"], "{}")
            case .everything:
                (
                    "35.0.4", ["files", "spreed", "calendar", "contacts", "deck", "collectives", "circles"],
                    #"{"spreed":{"config":{"conversations":{"can-create":true}}},"circles":{}}"#
                )
            }
        }
    }

    private func fixture(_ server: Server) async throws -> ContactCardFixture {
        let fixture = try await ContactCardFixture(name: "ws69-\(UUID().uuidString.prefix(8).lowercased())")
        let store = fixture.mirror.store
        let snapshot = server.snapshot
        try await store.save(
            serverSnapshot: ServerSnapshotRecord(
                loginId: fixture.loginId, serverVersion: snapshot.version, apps: snapshot.apps,
                capabilitiesJSON: snapshot.capabilities, checkedAt: 1))
        try await store.replaceTeams(
            [
                TeamRecord(
                    loginId: fixture.loginId, remoteId: "t1", displayName: "Kitchen crew",
                    rawJSON: #"{"id":"t1","initiator":{"level":9,"status":"Member"}}"#, fetchedAt: 1)
            ], loginId: fixture.loginId)
        let teams = server == .plain ? #"{"status":"empty"}"# : #"{"status":"ready","data":{"count":1}}"#
        for (kind, key, payload) in [
            (ServerResultKind.teams, ServerResultKind.teamsKey, teams),
            (.invitations, ServerResultKind.invitationsKey, #"{"status":"ready","data":[]}"#),
            (.sharedItems, "sookie", #"{"status":"ready","data":[]}"#),
            (.relatedItems, "sookie", server == .plain ? #"{"status":"empty"}"# : Self.related),
        ] {
            try await store.upsert(
                serverResult: ServerResultRecord(
                    loginId: fixture.loginId, kind: kind.rawValue, key: key, payloadJSON: payload,
                    fetchedAt: Int64(Date.now.timeIntervalSince1970)))
        }
        try await fixture.add(["UID:ada", "FN:Ada Forty", "CATEGORIES:Suppliers"])
        return fixture
    }

    private static let related = """
        {"status":"ready","data":{"talk":[{"id":"a","title":"Festival","url":"https://cloud0.example.invalid/call/a"}],\
        "calendar":[{"id":"b","title":"Personal"}],"deck":[{"id":"2","title":"Spring menu"}]}}
        """

    @Test("sidebar", arguments: Server.allCases)
    func sidebar(server: Server) async throws {
        let fixture = try await fixture(server)
        let host = try ShellHost(fixture.mirror, size: CGSize(width: 1_300, height: 1_100))
        defer { host.close() }
        let hasApps = server == .everything
        #expect(await waitUntil { Spoken.has("Suppliers", in: host.window) })
        if hasApps { #expect(await waitUntil { Spoken.has("External invitations", in: host.window) }) }
        try await host.settle(.milliseconds(600))
        let labels = Spoken.labels(host.window)
        for text in ["All contacts", "Favorites", "Inn", "Suppliers"] {
            #expect(labels.contains { $0.contains(text) }, "\(text) is CardDAV, which every server has")
        }
        for text in ["Kitchen crew", "New team…", "External invitations"] {
            #expect(labels.contains { $0.contains(text) } == hasApps, "\(text)")
        }
    }

    @Test("the card of an account", arguments: Server.allCases)
    func card(server: Server) async throws {
        let fixture = try await fixture(server)
        let id = try await fixture.add(
            ["UID:sookie", "FN:Sookie St. James", "EMAIL:sookie@example.invalid"], to: fixture.system)
        let (host, browser) = try fixture.detail()
        defer { host.close() }
        let hasApps = server == .everything
        browser.selection = [id]
        #expect(await waitUntil { host.says("No shared items with this contact") || host.says("Spring menu") })
        if hasApps { #expect(await waitUntil { host.says("Talk conversations") }) }
        try await host.settle(.milliseconds(400))
        let labels = host.elements().map(\.words)
        #expect(labels.contains("Talk") == hasApps)
        for text in ["Talk conversations", "Festival", "Calendars", "Personal", "Deck boards", "Spring menu"] {
            #expect(labels.contains { $0.contains(text) } == hasApps, "\(text)")
        }
        #expect(labels.contains { $0.contains("New message") })
    }

    @Test func aTeamOffersOnlyWhatTheServerCanMake() {
        func offered(_ server: Server) -> [TeamResourceKind] {
            let snapshot = ServerSnapshot(
                serverVersion: server.snapshot.version, apps: server.snapshot.apps,
                capabilitiesJSON: server.snapshot.capabilities, refusedFeatures: [], checkedAt: .now)
            return TeamResourceKind.offered { $0.isAvailable(on: snapshot) }
        }
        #expect(offered(.plain) == [.folder])
        #expect(offered(.everything) == [.folder, .conversation, .collective, .calendar])
    }
}
