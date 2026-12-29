// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI
import Testing

@testable import NextcloudMail

/// Pictures for a person to look at, so off unless asked for:
///
/// ```
/// TEST_RUNNER_NCM_TEAMS_RENDER=1 xcodebuild … test -only-testing:NextcloudMailTests/TeamsRenderingTests
/// ```
///
/// The files go to `ncmail-teams` in the sandbox's temporary directory.
@Suite(
    "Teams: rendering", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_TEAMS_RENDER"] != nil))
@MainActor
struct TeamsRenderingTests {
    private let folder: URL
    private static let looks: [(String, ShellHost.Look)] = [
        ("", .init()), ("-dark", .init(appearance: .darkAqua)),
        ("-rtl", .init(isRightToLeft: true, locale: Locale(identifier: "ar"))),
    ]

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-teams")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func save(_ host: ShellHost, _ name: String) async throws {
        try await host.settle(.milliseconds(1_300))
        try #require(try host.image().representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    /// Each scene has a login of its own: the app keeps a login's teams for as long as it runs.
    @Test(arguments: [
        "team", "outside", "pending", "invited", "group", "chart", "contact",
    ])
    func window(scene: String) async throws {
        let f = try await TeamsScene(login: "teams-\(scene)")
        let scope: ContactsScope =
            switch scene {
            case "outside", "pending", "invited": .team(scene)
            case "group": .userGroup("crew")
            case "chart": .organizationChart
            case "contact": .all
            default: .team("inn")
            }
        for (suffix, look) in Self.looks {
            let host = try ShellHost(f.mail.mirror, size: CGSize(width: 1_280, height: 860), look: look)
            defer { host.close() }
            host.session.navigation.select(.contacts(sessionId: f.sessionId, scope: scope))
            #expect(await waitUntil { TeamsModels.model(f.sessionId, session: host.session).teams.count == 5 })
            #expect(await waitUntil { host.session.calendar.features.has(.teamCalendar, loginId: f.mail.loginId) })
            if scene == "contact" {
                var list: NSTableView?
                #expect(
                    await waitUntil {
                        list = host.views(NSTableView.self).first { $0.numberOfRows == 7 }
                        return list != nil
                    })
                // Sookie: the list is by name.
                list?.selectRowIndexes([4], byExtendingSelection: false)
            } else if scene == "chart" {
                #expect(await waitUntil { Spoken.has("Sookie St. James", in: host.window) })
                let label = try #require(Spoken.labels(host.window).first { $0.contains("Sookie St. James") })
                try Spoken.press(label, in: host.window)
            }
            try await save(host, "\(scene)\(suffix)")
        }
    }

    @Test func narrowTeam() async throws {
        let f = try await TeamsScene(login: "teams-narrow")
        let host = try ShellHost(f.mail.mirror, size: CGSize(width: 300, height: 760), takesClicks: true) { _ in
            AnyView(TeamDetailView(sessionId: f.sessionId, teamId: "inn"))
        }
        defer { host.close() }
        try await save(host, "narrow")
    }

    private func sheet<Content: View>(
        _ name: String, _ f: TeamsScene, _ look: ShellHost.Look, height: CGFloat,
        prepare: (ShellHost) async throws -> Void = { _ in },
        @ViewBuilder _ content: @escaping (TeamsModel) -> Content
    ) async throws {
        let host = try ShellHost(f.mail.mirror, size: CGSize(width: 560, height: height), look: look, takesClicks: true)
        { session in
            AnyView(
                content(TeamsModels.model(f.sessionId, session: session))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(.background))
        }
        defer { host.close() }
        try await host.settle(.seconds(1))
        try await prepare(host)
        try await save(host, name)
    }

    @Test func sheets() async throws {
        let f = try await TeamsScene(login: "teams-sheets")
        let picture = try #require(TeamsScene.picture())
        for (suffix, look) in Self.looks {
            let session = try ShellHost(f.mail.mirror)
            let teams = TeamsModels.model(f.sessionId, session: session.session)
            #expect(await waitUntil { teams.teams.count == 5 })
            session.close()
            let team = try #require(teams.team("inn"))

            try await sheet("add\(suffix)", f, look, height: 440) { AddTeamMembersSheet(team: team, teams: $0) }
            try await sheet("settings\(suffix)", f, look, height: 660) {
                TeamSettingsSheet(
                    team: team, teams: $0, sessionId: f.sessionId, picture: TeamPicture(data: picture),
                    hasPictures: true)
            }
            try await sheet("add-chosen\(suffix)", f, look, height: 500) { host in
                for name in ["Luke Danes", "Hep Alien", "Max Medina"] {
                    let label = try #require(Spoken.labels(host.window).first { $0.hasPrefix(name) })
                    try Spoken.press(label, in: host.window)
                    try await host.settle()
                }
            } _: {
                AddTeamMembersSheet(team: team, teams: $0)
            }
            try await sheet("settings-passwords\(suffix)", f, look, height: 660) { host in
                let scroll = try #require(host.views(NSScrollView.self).max { $0.frame.height < $1.frame.height })
                scroll.documentView?.scroll(NSPoint(x: 0, y: 100_000))
            } _: {
                TeamSettingsSheet(team: team, teams: $0, sessionId: f.sessionId, picture: nil, hasPictures: true)
            }
            try await sheet("new\(suffix)", f, look, height: 260) { NewTeamSheet(teams: $0, canBeLocal: true) { _ in } }
            for kind in TeamResourceKind.allCases {
                try await sheet("make-\(kind.rawValue)\(suffix)", f, look, height: 220) { _ in
                    TeamResourceSheet(kind: kind, team: team) { _ in nil }
                }
            }
            let chart = OrgChart([
                OrgPerson(
                    id: 1, bookId: 1, uid: "l", name: "Lorelai Gilmore", title: "Owner", organization: "Dragonfly Inn"),
                OrgPerson(id: 2, bookId: 1, uid: "s", name: "Sookie St. James", title: "Chef", managerUid: "l"),
                OrgPerson(id: 3, bookId: 1, uid: "m", name: "Michel Gerard", title: "Concierge", managerUid: "l"),
            ])
            try await sheet("card-chart\(suffix)", f, look, height: 420) { _ in
                OrgChartSheet(chart: chart, highlighted: 2) { _ in }
            }
        }
    }
}

/// The people of the Dragonfly Inn, their teams, a group, a chart and a server that has everything.
@MainActor
struct TeamsScene {
    let mail: HintMirror
    let sessionId: String

    init(login: String) async throws {
        mail = try await HintMirror(messages: 1, login: login)
        let identity = mail.mirror.identities[0]
        sessionId = AccountSession.identifier(server: identity.serverURL, loginName: identity.loginName)
        let store = mail.store
        try await store.save(
            serverSnapshot: ServerSnapshotRecord(
                loginId: mail.loginId, serverVersion: "36.0.0", apps: ["calendar", "contacts", "collectives", "deck"],
                capabilitiesJSON:
                    #"{"circles":{"status":{"globalScale":false}},"spreed":{"config":{"conversations":{"can-create":true}}}}"#,
                checkedAt: 1))
        try await addCards()
        try await addTeams()
        try await answer(
            .userGroups, ServerResultKind.teamsKey, [UserGroup(id: "crew", name: "Kitchen crew", count: 3)])
        try await answer(.groupMembers, "crew", ["sookie", "michel", "kirk"])
        try await answer(
            .teamResources, "inn",
            [
                TeamResourceItem(
                    itemId: "1", name: "Menus", url: "https://x.example/f/1", provider: "files", providerName: "Files"),
                TeamResourceItem(
                    itemId: "2", name: "Dragonfly Inn", url: "https://x.example/c/2", emoji: "🌻",
                    provider: "collectives",
                    providerName: "Collective"),
                TeamResourceItem(
                    itemId: "3", name: "Reception", url: "https://x.example/t/3", provider: "talk", providerName: "Talk"
                ),
            ])
        try await answer(.teamPicture, "inn", TeamPicture(data: try #require(Self.picture())))
        try await answer(
            .teamCandidates, "",
            [
                TeamCandidate(id: "luke", type: .user, name: "Luke Danes", detail: "luke@example.com"),
                TeamCandidate(id: "crew", type: .group, name: "Kitchen crew"),
                TeamCandidate(id: "band", type: .team, name: "Hep Alien", detail: "Team owned by Lane Kim"),
                TeamCandidate(id: "mia@example.com", type: .mail, name: "Mia Halloway", detail: "mia@example.com"),
                TeamCandidate(
                    id: "max@chilton.example", type: .user, name: "Max Medina", detail: "max@chilton.example",
                    isRemote: true),
            ])
        try await answer(
            .relatedItems, "sookie",
            RelatedItems(
                talk: [.init(id: "a", title: "Reception", url: "https://x.example/call/a")],
                calendar: [.init(id: "b", title: "Menu tasting", url: "https://x.example/cal/b")],
                deck: [.init(id: "c", title: "Order flour", url: "https://x.example/deck/c")]))
        try await store.upsert(
            serverResult: ServerResultRecord(
                loginId: mail.loginId, kind: ServerResultKind.sharedItems.rawValue, key: "sookie",
                payloadJSON:
                    #"{"status":"ready","data":[{"id":"1","name":"Menus","path":"/Menus","itemType":"folder","fileId":1,"time":1791128490,"direction":"outgoing"}]}"#,
                fetchedAt: Int64(Date.now.timeIntervalSince1970)))
        var calendar = try #require(try await store.calendars(loginId: mail.loginId).first)
        let share = CalendarShare(
            principal: TeamCalendars.principal("inn"), displayName: "Dragonfly Inn", canWrite: false)
        calendar.sharesJSON = String(decoding: try JSONEncoder().encode([share]), as: UTF8.self)
        try await store.upsert(calendar: calendar)
    }

    private func answer(_ kind: ServerResultKind, _ key: String, _ value: some Encodable) async throws {
        let data = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        try await mail.store.upsert(
            serverResult: ServerResultRecord(
                loginId: mail.loginId, kind: kind.rawValue, key: key,
                payloadJSON: #"{"status":"ready","data":\#(data)}"#, fetchedAt: Int64(Date.now.timeIntervalSince1970)))
    }

    private func addCards() async throws {
        let store = mail.store
        let books = try await store.syncAddressBooks(
            [
                AddressBookRecord(
                    loginId: mail.loginId, url: "/books/lorelai/z-server-generated--system/", displayName: "Accounts",
                    isReadOnly: true),
                AddressBookRecord(loginId: mail.loginId, url: "/books/lorelai/contacts/", displayName: "Contacts"),
            ], loginId: mail.loginId)
        let people: [(book: Int, uid: String, name: String, title: String, org: String, manager: String?)] = [
            (0, "lorelai", "Lorelai Gilmore", "Owner", "Dragonfly Inn", nil),
            (0, "sookie", "Sookie St. James", "Chef", "Dragonfly Inn", "lorelai"),
            (0, "michel", "Michel Gerard", "Concierge", "Dragonfly Inn", "lorelai"),
            (0, "derek", "Derek Poe", "Night porter", "Dragonfly Inn", "michel"),
            (0, "tobin", "Tobin Marsh", "Night manager", "Dragonfly Inn", "michel"),
            (1, "taylor", "Taylor Doose", "Selectman", "Stars Hollow", nil),
            (1, "kirk", "Kirk Gleason", "Assistant", "Stars Hollow", "taylor"),
        ]
        for person in people {
            let manager = person.manager.flatMap { uid in people.first { $0.uid == uid } }
            let lines =
                [
                    "BEGIN:VCARD", "VERSION:3.0", "UID:\(person.uid)", "FN:\(person.name)", "TITLE:\(person.title)",
                    "ORG:\(person.org)",
                ] + (manager.map { ["X-MANAGERSNAME;UID=\($0.uid):\($0.name)"] } ?? []) + ["END:VCARD", ""]
            try await store.upsert(
                contact: ContactRecord(
                    addressBookId: try #require(books[person.book].id), href: "/\(person.uid).vcf", uid: person.uid,
                    vcard: lines.joined(separator: "\r\n"), displayName: person.name, syncedAt: 1),
                emails: [])
        }
    }

    private func addTeams() async throws {
        let store = mail.store
        func team(_ id: String, _ name: String, _ level: Int?, _ status: String, config: Int, count: Int) -> TeamRecord
        {
            let initiator = level.map { #"{"level":\#($0),"status":"\#(status)","singleId":"me"}"# } ?? "null"
            let raw = #"""
                {"description":"\#(id == "inn" ? "Everybody who keeps the inn running." : "")","config":\#(config),
                "populationInherited":\#(count),"owner":{"displayName":"Taylor Doose"},"initiator":\#(initiator),
                "url":"https://x.example/team/\#(id)",
                "settings":{"enforce_password":"true","password_single_enabled":"true","hasPassword":true}}
                """#
            return TeamRecord(loginId: mail.loginId, remoteId: id, displayName: name, rawJSON: raw, fetchedAt: 1)
        }
        let teams = try await store.replaceTeams(
            [
                team("inn", "Dragonfly Inn", 9, "Member", config: 32768 + 8192 + 24, count: 12),
                team("outside", "Town meeting", nil, "", config: 24, count: 31),
                team("pending", "Festival planning", 0, "Requesting", config: 24, count: 8),
                team("invited", "Book club", 0, "Invited", config: 0, count: 5),
                team("band", "Hep Alien", 1, "Member", config: 0, count: 4),
            ], loginId: mail.loginId)
        func member(
            _ id: String, _ name: String, _ level: Int, source: Int = 1, status: String = "Member"
        ) -> TeamMemberRecord {
            let raw = #"""
                {"id":"m-\#(id)","userId":"\#(id)","userType":\#(source),"level":\#(level),"status":"\#(status)",
                "singleId":"\#(level == 9 ? "me" : id)","local":true,"basedOn":{"source":\#(source),"name":"x"}}
                """#
            return TeamMemberRecord(teamId: 0, userId: "\(source):\(id)", displayName: name, rawJSON: raw)
        }
        let inn = try #require(teams.first { $0.remoteId == "inn" }?.id)
        try await store.replaceTeamMembers(
            [
                member("lorelai", "Lorelai Gilmore", 9), member("michel", "Michel Gerard", 4),
                member("sookie", "Sookie St. James", 1), member("Kitchen", "Kitchen", 1, source: 2),
                member("rune@example.com", "rune@example.com", 1, source: 4),
                member("kirk", "Kirk Gleason", 0, status: "Requesting"),
            ], teamId: inn)
        try await store.upsert(
            serverResult: ServerResultRecord(
                loginId: mail.loginId, kind: ServerResultKind.teams.rawValue, key: ServerResultKind.teamsKey,
                payloadJSON: #"{"status":"ready","data":{"count":5}}"#, fetchedAt: 1))
    }

    /// A gradient, so that a crop or a stretch would show.
    static func picture() -> Data? {
        let side = 256
        guard
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(red: 0.18, green: 0.55, blue: 0.34, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.setFillColor(CGColor(red: 0.98, green: 0.8, blue: 0.2, alpha: 1))
        context.fillEllipse(in: CGRect(x: 64, y: 64, width: 128, height: 128))
        return context.makeImage().flatMap {
            NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [:])
        }
    }
}
