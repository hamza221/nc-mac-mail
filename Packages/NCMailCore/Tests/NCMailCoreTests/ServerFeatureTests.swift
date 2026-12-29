// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing

@testable import NCMailCore

/// A server that has everything, from which each test takes one thing away.
private func snapshot(
    _ version: ServerVersion,
    without app: String? = nil,
    refused: Set<ServerFeature> = []
) -> ServerSnapshot {
    var capabilities: [String: AnyJSON] = [
        "dav": .object(["absence-supported": .bool(true)]),
        "spreed": .object(["config": .object(["conversations": .object(["can-create": .bool(true)])])]),
        "circles": .object(["status": .object(["globalScale": .bool(true)])]),
    ]
    if let app { capabilities[app] = nil }
    return ServerSnapshot(
        version: version,
        apps: Set(["calendar", "contacts", "tasks", "deck", "spreed", "circles", "collectives"]).subtracting(
            app.map { [$0] } ?? []),
        capabilities: .object(capabilities),
        refused: refused,
        checkedAt: Date(timeIntervalSince1970: 0)
    )
}

/// `docs/reference/server-features.md`, spelled out again so that a slip in either shows.
private struct Row: Sendable, CustomTestStringConvertible {
    let feature: ServerFeature
    /// The newest release without it and the first with it.
    var before: ServerVersion?
    var since: ServerVersion?
    /// What it goes away with: an app id, or the capability of the same name.
    var app: String?
    var testDescription: String { feature.rawValue }

    static let all: [Row] = [
        Row(feature: .absence, before: ServerVersion(27, 1, 11), since: ServerVersion(28)),
        Row(feature: .defaultInvitationCalendar, before: ServerVersion(28, 0, 14), since: ServerVersion(29)),
        Row(feature: .federatedCalendarSharing, before: ServerVersion(31, 0, 14), since: ServerVersion(32)),
        Row(feature: .defaultCalendarAlarms, before: ServerVersion(33, 0, 12), since: ServerVersion(34)),
        Row(feature: .invitationForwarding, before: ServerVersion(33, 0, 12), since: ServerVersion(34)),
        Row(feature: .delegation, before: ServerVersion(33, 0, 12), since: ServerVersion(34)),
        Row(feature: .mutedCalendars, before: ServerVersion(35, 0, 4), since: ServerVersion(36)),
        Row(feature: .extendedDateRange, before: ServerVersion(35, 0, 4), since: ServerVersion(36)),
        Row(feature: .proposals, before: ServerVersion(31, 0, 14), since: ServerVersion(32), app: "calendar"),
        Row(feature: .eventLinks, before: ServerVersion(31, 0, 14), since: ServerVersion(32), app: "calendar"),
        Row(feature: .appointments, app: "calendar"),
        Row(feature: .savedSettings, app: "calendar"),
        Row(feature: .publicCalendarPages, app: "calendar"),
        Row(feature: .publicLinkEmail, app: "calendar"),
        Row(feature: .talk, app: "spreed"),
        Row(feature: .talkRoomCreation, app: "spreed"),
        Row(feature: .teams, app: "circles"),
        Row(feature: .openInTasks, app: "tasks"),
        Row(feature: .openInDeck, app: "deck"),
        Row(feature: .teamResources, before: ServerVersion(28, 0, 14), since: ServerVersion(29), app: "circles"),
        Row(feature: .teamPicture, before: ServerVersion(33, 0, 12), since: ServerVersion(34), app: "circles"),
        Row(feature: .socialPictureSetting, app: "contacts"),
        Row(feature: .externalInvitations, app: "contacts"),
        Row(feature: .collectives, app: "collectives"),
        Row(feature: .teamCalendar, app: "calendar"),
        Row(feature: .localTeam, app: "circles"),
        Row(feature: .relatedItems, app: "circles"),
    ]
}

@Suite("Server features")
struct ServerFeatureTests {
    @Test func theTableHereCoversEveryFeature() {
        #expect(Set(Row.all.map(\.feature)) == Set(ServerFeature.allCases))
        #expect(Row.all.allSatisfy { $0.since != nil || $0.app != nil })
    }

    @Test("hidden on the release before, shown from the first release on", arguments: Row.all)
    fileprivate func version(_ row: Row) {
        if let before = row.before, let since = row.since {
            #expect(!row.feature.isAvailable(on: snapshot(before)))
            #expect(row.feature.isAvailable(on: snapshot(since)))
        } else {
            // No minimum version of its own: any server with the app has it.
            #expect(row.feature.isAvailable(on: snapshot(ServerVersion(25))))
        }
        #expect(row.feature.isAvailable(on: snapshot(ServerVersion(36))))
    }

    @Test("needs its app, and only its own app", arguments: Row.all)
    fileprivate func app(_ row: Row) {
        for app in ["calendar", "contacts", "tasks", "deck", "spreed", "circles", "collectives"] {
            let available = row.feature.isAvailable(on: snapshot(ServerVersion(36), without: app))
            #expect(available == (app != row.app))
        }
    }

    @Test("hidden before the first check", arguments: ServerFeature.allCases)
    func noSnapshot(_ feature: ServerFeature) {
        #expect(!feature.isAvailable(on: nil))
    }

    @Test("a refused feature is hidden, its neighbours are not", arguments: ServerFeature.allCases)
    func refused(_ feature: ServerFeature) {
        let server = snapshot(ServerVersion(36), refused: [feature])
        for other in ServerFeature.allCases {
            #expect(other.isAvailable(on: server) == (other != feature))
        }
    }

    @Test func absenceFollowsTheCapabilityOnceThereIsOne() {
        var server = snapshot(ServerVersion(30, 0, 9))
        server.capabilities = .object([:])
        #expect(ServerFeature.absence.isAvailable(on: server))
        server.version = ServerVersion(31)
        #expect(!ServerFeature.absence.isAvailable(on: server))
    }

    @Test func talkWithoutTheRightToCreateStillOffersExistingRooms() {
        var server = snapshot(ServerVersion(36))
        server.capabilities = .object([
            "spreed": .object(["config": .object(["conversations": .object(["can-create": .bool(false)])])])
        ])
        #expect(ServerFeature.talk.isAvailable(on: server))
        #expect(!ServerFeature.talkRoomCreation.isAvailable(on: server))
    }

    @Test func aTeamCanBeLocalOnlyOnAGlobalScaleServer() {
        var server = snapshot(ServerVersion(36))
        server.capabilities = .object(["circles": .object(["status": .object(["globalScale": .bool(false)])])])
        #expect(ServerFeature.teams.isAvailable(on: server))
        #expect(!ServerFeature.localTeam.isAvailable(on: server))
    }

    @Test func versionsCompareByNumber() {
        #expect(ServerVersion(9, 1, 0) < ServerVersion(32))
        #expect(ServerVersion(32, 0, 9) < ServerVersion(32, 0, 15))
        #expect(ServerVersion(33, 0, 12) < ServerVersion(34))
    }

    @Test func aStoredRowReadsBackTheSame() throws {
        let server = snapshot(ServerVersion(34, 0, 7), refused: [.proposals])
        let row = ServerSnapshot(
            serverVersion: server.version.description,
            apps: server.apps.sorted(),
            capabilitiesJSON: try server.capabilitiesJSON(),
            refusedFeatures: server.refused.map(\.rawValue) + ["aFeatureOfTheFuture"],
            checkedAt: server.checkedAt
        )
        #expect(row == server)
    }

    @Test func anUnreadableRowCountsAsNeverChecked() {
        for (version, capabilities) in [("", "{}"), ("dev", "{}"), ("36.0.0", "")] {
            #expect(
                ServerSnapshot(
                    serverVersion: version, apps: ["calendar"], capabilitiesJSON: capabilities, refusedFeatures: [],
                    checkedAt: .distantPast) == nil)
        }
        #expect(ServerVersion("36") == ServerVersion(36))
    }

    /// These are in users' databases.
    @Test func storedNamesDoNotChange() {
        #expect(
            ServerFeature.allCases.map(\.rawValue) == [
                "absence", "federatedCalendarSharing", "defaultCalendarAlarms",
                "defaultInvitationCalendar", "invitationForwarding", "delegation",
                "mutedCalendars", "extendedDateRange", "appointments", "proposals", "savedSettings",
                "eventLinks", "publicCalendarPages", "publicLinkEmail", "talk", "talkRoomCreation", "teams",
                "openInTasks", "openInDeck", "teamResources", "teamPicture", "socialPictureSetting",
                "externalInvitations", "collectives", "teamCalendar", "localTeam", "relatedItems",
            ])
    }
}
