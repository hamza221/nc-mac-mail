// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailNet
import NCMailStore
import Testing

@testable import NextcloudMail

/// A reminder from a real server: the app's own engine mirrors the calendars, and what it hands to
/// the notification centre is compared with the event another client wrote. The centre is the fake
/// one, so nothing is shown and nobody is asked.
///
/// Off by default. Put an event on the server first, with a display alarm, and say when it rings:
///
/// ```
/// TEST_RUNNER_NCMAIL_LIVE_REMINDERS=http://nextcloud.local TEST_RUNNER_NCMAIL_LIVE_USER=admin \
///   TEST_RUNNER_NCMAIL_LIVE_PASSWORD=admin TEST_RUNNER_NCMAIL_LIVE_UID=ncmail-ws58-a \
///   TEST_RUNNER_NCMAIL_LIVE_RINGS=1800000000 xcodebuild … \
///   -only-testing:NextcloudMailTests/ReminderLiveTests test
/// ```
@Suite("Reminders against a live server", .serialized)
@MainActor
struct ReminderLiveTests {
    nonisolated static let environment = ProcessInfo.processInfo.environment

    @Test(.enabled(if: ReminderLiveTests.environment["NCMAIL_LIVE_REMINDERS"] != nil), .timeLimit(.minutes(3)))
    func aServersEventIsPlanned() async throws {
        let environment = Self.environment
        let server = try #require(environment["NCMAIL_LIVE_REMINDERS"].flatMap(URL.init(string:)))
        let user = try #require(environment["NCMAIL_LIVE_USER"])
        let password = try #require(environment["NCMAIL_LIVE_PASSWORD"])
        let uid = try #require(environment["NCMAIL_LIVE_UID"])
        let rings = try #require(environment["NCMAIL_LIVE_RINGS"].flatMap(TimeInterval.init))

        let store = try MailStore.inMemory()
        let engine = AccountEngine(store: store, status: AppStatus())
        defer { engine.stopAll() }
        let session = AccountSession(
            server: server, credentials: BasicCredentials(loginName: user, appPassword: password))
        let catalog = CalendarCatalog(store: store)
        catalog.watch([(session.id, session.identity)])
        let center = FakeReminderCenter()
        let reminders = CalendarReminders(
            store: store, access: SignedInCalendars(catalog: catalog) { false }, center: center,
            settings: CalendarAlertSettings(
                defaults: try #require(UserDefaults(suiteName: "ws58-live-\(UUID().uuidString)"))))
        reminders.start(system: NotificationCenter(), workspace: NotificationCenter())
        defer { reminders.stop() }
        engine.start(accounts: [session])

        #expect(await waitUntil({ center.pending.values.contains { $0.uid == uid } }, limit: .seconds(90)))
        let mine = center.pending.values.filter { $0.uid == uid }
        #expect(mine.map(\.fireDate) == [Date(timeIntervalSince1970: rings)])
        #expect(center.pending.count <= ReminderPlanner.limit)
        let reminder = try #require(mine.first)
        FileHandle.standardError.write(
            Data(
                "  [measured] live WS-58: \(center.pending.count) planned; \(reminder.title) | \(reminder.body) | \(reminder.actions.map(\.rawValue))\n"
                    .utf8))
    }
}
