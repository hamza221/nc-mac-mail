// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailNet
import NCMailStore
import SwiftUI
import Testing

@testable import NextcloudMail

/// The whole app in its real window, with its real engines, against a live server. Off unless asked
/// for. It makes one event and deletes it again; the pictures go to `ncmail-live` in the sandbox's
/// temporary directory:
///
/// ```
/// TEST_RUNNER_NCMAIL_LIVE_APP=http://nextcloud.local TEST_RUNNER_NCMAIL_LIVE_USER=admin \
///   TEST_RUNNER_NCMAIL_LIVE_PASSWORD=admin \
///   xcodebuild … test -only-testing:NextcloudMailTests/CalendarAppLiveTests
/// ```
@Suite(
    "The app with a calendar against a live server", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCMAIL_LIVE_APP"] != nil))
@MainActor
struct CalendarAppLiveTests {
    private func save(_ image: NSBitmapImageRep, _ name: String) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-live")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(image.representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    @Test("mail and calendars arrive, an event is made in the editor, reaches the server, and is deleted")
    func everything() async throws {
        let environment = ProcessInfo.processInfo.environment
        let server = try #require(environment["NCMAIL_LIVE_APP"].flatMap(URL.init(string:)))
        let name = try #require(environment["NCMAIL_LIVE_USER"])
        let password = try #require(environment["NCMAIL_LIVE_PASSWORD"])
        let credentials = Credentials(server: server, loginName: name, appPassword: password)
        let account = AccountSession(server: server, credentials: credentials)
        let store = try MailStore.inMemory()
        let session = AppSession(store: store, initialTheme: .nextcloud, accounts: [account])
        session.connectCalendarToEngines()
        defer { session.engine.stopAll() }
        let updater = AppUpdater(defaults: try #require(UserDefaults(suiteName: "ncmail-live-app")))
        let controller = NSHostingController(
            rootView: RootSplitView(session: session).environment(session).environment(updater)
                .ncTheme(.nextcloud))
        controller.sceneBridgingOptions = .all
        let window = OffScreenWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_440, height: 860),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentViewController = controller
        window.setContentSize(CGSize(width: 1_440, height: 860))
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        defer { window.close() }

        // What `AppSession.start()` does with the accounts of the Keychain.
        session.engine.start(accounts: [account])
        await session.navigation.load()
        let shell = session.calendar
        await shell.load()
        #expect(await waitUntil({ shell.catalog.hasCalendars }, limit: .seconds(60)))
        let login = try #require(try await store.logins().first?.id)
        #expect(
            await eventually(
                { try await !store.calendarObjects(overlapping: 0..<4_000_000_000).isEmpty }, limit: .seconds(120)))
        #expect(
            await eventually({ try await store.serverSnapshot(loginId: login) != nil }, limit: .seconds(30)))

        shell.setAgendaOpen(true)
        try await Task.sleep(for: .seconds(2))
        try save(try ShellHost.image(of: window), "mail")
        session.navigation.setShowingCalendar(true)
        for mode in [CalendarGridMode.week, .month] {
            shell.view.show(mode)
            try await Task.sleep(for: .seconds(2))
            try save(try ShellHost.image(of: window), "calendar-\(mode.rawValue)")
        }

        // Through the editor, the queue and the drainer of this login.
        let title = "ncmail-app-" + UUID().uuidString.prefix(8).lowercased()
        let start = shell.clock.today.start(in: shell.clock.timeZone).addingTimeInterval(9 * 3_600)
        shell.editor?.edit(.new(EventSeed(start: start, title: title)))
        #expect(await waitUntil { shell.eventEditor?.session?.model.isNew == true })
        let model = try #require(shell.eventEditor?.session?.model)
        model.run { await $0.save(.occurrence) }
        #expect(await waitUntil { shell.eventEditor?.session == nil })
        func object() async throws -> CalendarObjectRecord? {
            try await store.calendarObjects(overlapping: 0..<4_000_000_000).first { $0.summary == title }
        }
        #expect(
            await eventually(
                {
                    let isSent = try await store.pendingOperations(loginId: login).isEmpty
                    return try await object()?.etag != nil && isSent
                }, limit: .seconds(30)))
        let row = try #require(try await object())
        let calendar = try #require(try await store.calendars(loginId: login).first { $0.id == row.calendarId })
        let dav = DAVClient(server: server, credentials: BasicCredentials(loginName: name, appPassword: password))
        let folder = dav.resolve(href: calendar.url)
        let held = try await dav.calendarMultiget(folder, hrefs: [row.href])
        #expect(held.first?.calendarData?.contains("SUMMARY:\(title)") == true)
        shell.view.show(.week)
        try await Task.sleep(for: .seconds(1))
        try save(try ShellHost.image(of: window), "calendar-with-event")

        let slot = ICalRecurrenceID(rawValue: ICalDateTime.utc(start).raw)
        shell.editor?.edit(.existing(objectId: row.id, recurrenceID: slot))
        #expect(await waitUntil { shell.eventEditor?.session?.model.isNew == false })
        shell.eventEditor?.session?.model.run { await $0.delete($0.deletionScopes.first ?? .occurrence) }
        #expect(await waitUntil { shell.eventEditor?.session == nil })
        #expect(
            await eventually(
                {
                    let isSent = try await store.pendingOperations(loginId: login).isEmpty
                    return try await object() == nil && isSent
                }, limit: .seconds(30)))
        let home = server.appending(path: "remote.php/dav/calendars/\(name)", directoryHint: .isDirectory)
        if let bin = try await dav.calendarHome(home).trashBin {
            for object in try await dav.trashedObjects(in: bin) where object.calendarData.contains(title) {
                try await dav.delete(object.url)
            }
        }
    }
}
