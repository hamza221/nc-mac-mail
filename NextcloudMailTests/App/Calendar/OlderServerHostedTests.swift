// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailStore
import SwiftUI
import Testing

@testable import NextcloudMail

/// What the calendar's surfaces say on the servers people have: an old one without the Calendar app, one with
/// it that is not new enough for everything, and one that has it all. The stored snapshot is the only thing
/// that differs, as in the app
/// ([ADR-0151](../../../docs/decisions/0151-server-features-come-from-the-version-and-the-app-list.md)).
@Suite("Calendar on older and smaller servers", .serialized)
@MainActor
struct OlderServerHostedTests {
    enum Server: CaseIterable, CustomTestStringConvertible {
        case withoutTheApp
        case withTheApp
        case everything

        var testDescription: String {
            switch self {
            case .withoutTheApp: "31 without the Calendar app"
            case .withTheApp: "33 with it"
            case .everything: "36 with every app"
            }
        }

        var snapshot: (version: String, apps: [String], capabilities: String) {
            switch self {
            case .withoutTheApp: ("31.0.14", ["files", "mail"], "{}")
            case .withTheApp: ("33.0.12", ["files", "mail", "calendar"], "{}")
            case .everything:
                (
                    "36.0.0", ["files", "mail", "calendar", "tasks", "deck"],
                    #"{"dav":{"absence-supported":true},"spreed":{"config":{"conversations":{"can-create":true}}},"circles":{}}"#
                )
            }
        }

        var hasApp: Bool { self != .withoutTheApp }
        var isNew: Bool { self == .everything }
    }

    private struct Setup {
        let mirror: ShellMirror
        let loginId: Int64
        /// The user's own calendar, which has a public link.
        let calendar: CalendarRecord
    }

    private func setup(_ server: Server) async throws -> Setup {
        let mirror = try await ShellMirror.seed(messages: 1)
        let loginId = try #require(try await mirror.store.logins().first?.id)
        let snapshot = server.snapshot
        try await mirror.store.save(
            serverSnapshot: ServerSnapshotRecord(
                loginId: loginId, serverVersion: snapshot.version, apps: snapshot.apps,
                capabilitiesJSON: snapshot.capabilities, checkedAt: 1))
        var calendar = try #require(
            try await mirror.store.calendars(loginId: loginId).first { $0.displayName == "Dragonfly Inn" })
        (calendar.canShare, calendar.canPublish, calendar.isDefaultSchedule) = (true, true, true)
        calendar.publishURL = "https://cloud0.example.invalid/remote.php/dav/public-calendars/abc"
        return Setup(
            mirror: mirror, loginId: loginId, calendar: try await mirror.store.upsert(calendar: calendar))
    }

    private func connect(_ session: AppSession) {
        let shell = session.calendar
        var services = BookingServices(shell: shell)
        services.refresh = { _, _ in true }
        shell.booking = BookingCenter(services: services) { $0 === shell.view }
    }

    private func expect(
        _ labels: [String], _ text: String, _ isThere: Bool, _ surface: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(
            labels.contains { $0.contains(text) } == isThere,
            "\(surface): “\(text)” should be \(isThere ? "there" : "hidden")", sourceLocation: sourceLocation)
    }

    @Test("sidebar and toolbar", arguments: Server.allCases)
    func window(server: Server) async throws {
        let setup = try await setup(server)
        let host = try ShellHost(setup.mirror)
        defer { host.close() }
        connect(host.session)
        #expect(await waitUntil { host.session.calendar.catalog.hasCalendars })
        host.session.navigation.setShowingCalendar(true)
        #expect(await waitUntil { Spoken.has("My calendars", in: host.window) })
        if server.hasApp {
            #expect(await waitUntil { host.visibleToolbarItems.contains("calendar.new") })
        }
        try await host.settle(.milliseconds(600))
        let sidebar = Spoken.labels(host.window)
        expect(sidebar, "Appointment schedules", server.hasApp, "sidebar")
        expect(sidebar, "Meeting proposals", server.hasApp, "sidebar")
        expect(sidebar, "Delegates", server.isNew, "sidebar")
        // Plain CalDAV is on every server.
        expect(sidebar, "Trash Bin", true, "sidebar")
        #expect(host.visibleToolbarItems.contains("calendar.new") == server.hasApp)
        #expect(host.visibleToolbarItems.contains("calendar.search"))
    }

    @Test("a calendar's menu, its form and its sharing", arguments: Server.allCases)
    func management(server: Server) async throws {
        let setup = try await setup(server)
        let host = try ShellHost(setup.mirror, size: CGSize(width: 1_100, height: 900), takesClicks: true) { session in
            AnyView(ManagementSurfaces(shell: session.calendar, record: setup.calendar))
        }
        defer { host.close() }
        let shell = host.session.calendar
        #expect(await waitUntil { shell.features.has(.publicCalendarPages, loginId: setup.loginId) == server.hasApp })
        #expect(await waitUntil { Spoken.has("Copy Subscription Link", in: host.window) })
        try await host.settle(.milliseconds(600))
        let labels = Spoken.labels(host.window)
        for text in ["Edit…", "Share…", "Copy Public Link", "Copy Internal Link", "Export…", "Never show me as busy"] {
            expect(labels, text, true, "management")
        }
        #expect(
            CalendarLinks(try #require(CalendarInfo(setup.calendar)), server: nil, hasPages: true).publicLink != nil)
        // The page of a link is the app's; the feed is the server's.
        #expect(labels.contains("Copy Link") == server.hasApp)
        expect(labels, "Copy Embed Code", server.hasApp, "sharing")
        expect(labels, "Mute reminders", server.isNew, "form")
        expect(labels, "Default reminder", server.isNew, "form")
    }

    @Test("all details of an event", arguments: Server.allCases)
    func editor(server: Server) async throws {
        let setup = try await setup(server)
        let host = try ShellHost(setup.mirror, size: CGSize(width: 900, height: 760), takesClicks: true) { session in
            AnyView(EditorSurface(shell: session.calendar))
        }
        defer { host.close() }
        let shell = host.session.calendar
        #expect(await waitUntil { shell.canCreateEvents })
        let center = try #require(shell.eventEditor)
        // The user organises it, so everything is theirs to change.
        try await CalendarMirrorFixture.write(
            "own",
            [
                "SUMMARY:Rota", "DTSTART:20270114T090000Z", "DTEND:20270114T100000Z",
                "ORGANIZER:mailto:lorelai@example.invalid", "ATTENDEE;CN=Sookie:mailto:sookie@example.invalid",
            ], component: "VEVENT", others: [], to: try #require(setup.calendar.id), in: setup.mirror.store,
            own: ["lorelai@example.invalid"])
        let object = try #require(
            try await setup.mirror.store.calendarObjects(uid: "own", loginId: setup.loginId).first)
        center.edit(.existing(objectId: object.id, recurrenceID: ICalRecurrenceID(rawValue: "20270114T090000Z")))
        await center.settle()
        let model = try #require(center.session?.model)
        model.isEditing = true
        #expect(await waitUntil { Spoken.has("When shared", in: host.window) || Spoken.has("Sookie", in: host.window) })
        try await host.settle(.milliseconds(600))
        let labels = Spoken.labels(host.window)
        expect(labels, "Add Talk Conversation", server.isNew, "editor")
        expect(labels, "Allow forwarding", server.isNew, "editor")
        // No server of these has a room.
        expect(labels, "Rooms and resources", false, "editor")
        expect(labels, "Add Reminder", true, "editor")
        #expect((model.link != nil) == server.hasApp)
    }

    @Test("settings", arguments: Server.allCases)
    func settings(server: Server) async throws {
        let snapshot = server.snapshot
        let host = try await CalendarSettingsHostedTests.host(version: snapshot.version, apps: snapshot.apps)
        defer { host.close() }
        let labels = Spoken.labels(host.window)
        expect(labels, "also saved for Nextcloud Calendar in the browser", server.hasApp, "settings")
        expect(labels, "Kept on this Mac.", !server.hasApp, "settings")
        // Since 29, and part of the server.
        expect(labels, "Default calendar for invitations", true, "settings")
        expect(labels, "Check Server Features", true, "settings")
    }
}

/// The menu as buttons, because an open menu is not in the window, beside both sheets.
private struct ManagementSurfaces: View {
    let shell: CalendarShell
    let record: CalendarRecord

    var body: some View {
        if let login = shell.catalog.logins.first, let calendar = login.calendars.first(where: { $0.id == record.id }) {
            HStack(alignment: .top) {
                VStack {
                    CalendarRowMenu(calendar: calendar, shell: shell, view: shell.view, moveUp: nil, moveDown: nil)
                }
                if let form = CalendarFormModel(record, sessionId: login.id, center: shell.management) {
                    CalendarFormSheet(model: form)
                }
                CalendarSharingSheet(
                    model: CalendarSharingModel(calendar, login: login, center: shell.management))
            }
            // Again when the server is known: a sheet reads that when it opens.
            .id(shell.features.has(.mutedCalendars, loginId: record.loginId))
        }
    }
}

private struct EditorSurface: View {
    let shell: CalendarShell

    var body: some View {
        if let center = shell.eventEditor, let model = center.session?.model {
            FullEventEditor(center: center, model: model)
        }
    }
}
