// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// The page's choices against a real server, off unless asked for. It makes one calendar and takes it
/// away again, and puts everything else back as it was:
///
/// ```
/// TEST_RUNNER_NCMAIL_LIVE_CALENDAR_SETTINGS=http://nextcloud.local TEST_RUNNER_NCMAIL_LIVE_USER=alice \
///   TEST_RUNNER_NCMAIL_LIVE_PASSWORD=alice \
///   xcodebuild … test -only-testing:NextcloudMailTests/CalendarSettingsLiveTests
/// ```
///
/// The settings of the Calendar app cannot be read over its API, so the test reads them from the page
/// the web client starts from. The app itself never does (ADR-0078).
@Suite(
    "Calendar settings against a live server", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCMAIL_LIVE_CALENDAR_SETTINGS"] != nil))
@MainActor
struct CalendarSettingsLiveTests {
    private static let prefix = "ncmail-ws59-"

    @MainActor
    private struct Live {
        let server: URL
        let name: String
        let password: String
        let dav: DAVClient
        let store: MailStore
        let shell: CalendarShell
        let model: CalendarLoginsModel
        let drainer: OperationDrainer
        let sync: CalendarSync
        let check: ServerFeatureCheck
        let loginId: Int64

        func drain() async throws {
            await shell.settleChoices()
            await drainer.drain()
            #expect(try await store.pendingOperations(loginId: loginId).isEmpty)
        }

        var home: URL {
            server.appending(path: "remote.php/dav/calendars/\(name)", directoryHint: .isDirectory)
        }

        func defaultCalendar() async throws -> URL? {
            try await dav.principal(try await dav.currentUserPrincipal()).defaultCalendar
        }

        func hasBirthdays() async throws -> Bool {
            try await dav.calendarHome(home).calendars.contains { $0.url.path().contains("/contact_birthdays/") }
        }

        /// One value of the web page's initial state.
        func webSetting(_ key: String) async throws -> Bool {
            var request = URLRequest(url: server.appending(path: "index.php/apps/calendar/"))
            let token = Data("\(name):\(password)".utf8).base64EncodedString()
            request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
            let page = String(decoding: try await URLSessionTransport().send(request).0, as: UTF8.self)
            let start = try #require(page.range(of: "id=\"initial-state\">"))
            let state = page[start.upperBound...]
            let end = try #require(state.range(of: "</script>"))
            let json = try JSONSerialization.jsonObject(with: Data(state[..<end.lowerBound].utf8)) as? [String: Any]
            let calendar = try #require(json?["calendar"] as? [String: Any])
            return try #require(calendar[key] as? NSNumber).boolValue
        }
    }

    private func live() async throws -> Live {
        let environment = ProcessInfo.processInfo.environment
        let server = try #require(environment["NCMAIL_LIVE_CALENDAR_SETTINGS"].flatMap(URL.init(string:)))
        let name = try #require(environment["NCMAIL_LIVE_USER"])
        let password = try #require(environment["NCMAIL_LIVE_PASSWORD"])
        let store = try MailStore.inMemory()
        let credentials = BasicCredentials(loginName: name, appPassword: password)
        let dav = DAVClient(server: server, credentials: credentials)
        let client = MailClient(server: server, credentials: credentials)
        let identity = ServerIdentity(serverURL: server, loginName: name)
        let loginId = try #require(try await store.ensureLogin(identity).id)
        let check = ServerFeatureCheck(store: store, client: client, loginId: loginId)
        let configuration = MutationQueueConfiguration(
            calendar: CalendarWriteSender(store: store, client: dav), calendarSettings: client)
        let queue = MutationQueue(store: store, configuration: configuration)
        let sync = CalendarSync(
            store: store, client: dav, loginId: loginId,
            pendingWrites: { try await queue.pendingDAVWrites(loginId: loginId) },
            snapshot: { await check.snapshot() })
        _ = try #require(await sync.syncNow())
        let shell = CalendarShell(store: store)
        shell.writer = { _ in queue.calendar }
        let sessionId = AccountSession.identifier(server: identity.serverURL, loginName: name)
        shell.catalog.watch([(sessionId, identity)])
        let model = CalendarLoginsModel(
            store: store, writer: { _ in queue.calendar }, check: { _ in await check.check() })
        model.watch([(sessionId, identity)])
        #expect(await waitUntil { model.logins.first?.choices.isEmpty == false && !shell.webLogins.isEmpty })
        return Live(
            server: server, name: name, password: password, dav: dav, store: store, shell: shell, model: model,
            drainer: OperationDrainer(store: store, loginId: loginId, configuration: configuration), sync: sync,
            check: check, loginId: loginId)
    }

    @Test("a setting of the web client is saved and put back")
    func webSetting() async throws {
        let live = try await live()
        let before = try await live.webSetting("show_week_numbers")
        // This Mac's copy may say something else than the web did.
        live.shell.change { $0.display.showsWeekNumbers = !before }
        live.shell.save(.showWeekNumbers, before ? "no" : "yes", keeping: ("test", ""))
        try await live.drain()
        let after = try await live.webSetting("show_week_numbers")
        live.shell.save(.showWeekNumbers, before ? "yes" : "no", keeping: ("test", ""))
        try await live.drain()
        #expect(after == !before)
        #expect(try await live.webSetting("show_week_numbers") == before)
        live.model.stop()
    }

    @Test("invitations go to another calendar, and back to the one before")
    func defaultCalendar() async throws {
        let live = try await live()
        let before = try #require(try await live.defaultCalendar())
        let other = live.home.appending(
            path: Self.prefix + UUID().uuidString.prefix(8).lowercased(), directoryHint: .isDirectory)
        try await live.dav.createCalendar(other, name: "WS-59 scratch", color: "#0082C9", components: ["VEVENT"])
        do {
            _ = try #require(await live.sync.syncNow())
            let rows = try await live.store.calendars(loginId: live.loginId)
            let (old, new) = (
                try #require(rows.first { $0.url.hasSuffix(before.path()) }?.id),
                try #require(rows.first { $0.url.contains(other.lastPathComponent) }?.id)
            )
            let login = try #require(live.model.logins.first)
            #expect(login.defaultCalendar == old)
            await live.model.setDefaultCalendar(new, of: login)
            try await live.drain()
            #expect(try await live.defaultCalendar()?.path() == other.path())
            _ = await live.sync.syncNow()
            #expect(try await live.store.calendar(id: new)?.isDefaultSchedule == true)

            await live.model.setDefaultCalendar(old, of: login)
            try await live.drain()
            #expect(try await live.defaultCalendar()?.path() == before.path())
        } catch {
            try? await live.dav.delete(other, permanently: true)
            throw error
        }
        try await live.dav.delete(other, permanently: true)
        #expect(try await live.defaultCalendar()?.path() == before.path())
        live.model.stop()
    }

    @Test("the birthday calendar is switched, and switched back")
    func birthdays() async throws {
        let live = try await live()
        let before = try await live.hasBirthdays()
        let login = try #require(live.model.logins.first)
        #expect(login.hasBirthdays == before)
        for isOn in [!before, before] {
            await live.model.setBirthdays(isOn, of: login)
            try await live.drain()
            #expect(try await live.hasBirthdays() == isOn)
            _ = await live.sync.syncNow()
            let model = live.model
            #expect(await waitUntil { model.logins.first?.hasBirthdays == isOn })
        }
        live.model.stop()
    }

    @Test("the server is asked again, and its addresses answer")
    func server() async throws {
        let live = try await live()
        let model = live.model
        #expect(await waitUntil { model.logins.first?.snapshot != nil })
        let login = try #require(model.logins.first)
        await model.check(login)
        #expect(live.model.checks.isEmpty)
        #expect(login.snapshot?.version.description.isEmpty == false)
        let principal = try #require(login.principalAddress)
        #expect(try await live.dav.principal(principal).url.path() == principal.path())
        live.model.stop()
    }
}
