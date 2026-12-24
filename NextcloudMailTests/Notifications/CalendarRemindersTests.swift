// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NCMailStore
import Testing
import UserNotifications

@testable import NextcloudMail

/// Holds what macOS would.
@MainActor
final class FakeReminderCenter: ReminderCenter {
    var pending: [String: EventReminder] = [:]
    var delivered: [EventReminder] = []
    private(set) var scheduled: [EventReminder] = []
    private(set) var removed: [String] = []
    private(set) var snoozeMinutes = 0
    private var handler: (@MainActor (EventReminderResponse) async -> Void)?

    func pendingReminders() async -> [EventReminder] { Array(pending.values) }
    func deliveredReminders() async -> [EventReminder] { delivered }
    func schedule(_ reminder: EventReminder) async {
        scheduled.append(reminder)
        pending[reminder.identifier] = reminder
    }
    func removePending(identifiers: [String]) {
        removed += identifiers
        for identifier in identifiers { pending[identifier] = nil }
    }
    func removeDelivered(identifiers: [String]) { delivered.removeAll { identifiers.contains($0.identifier) } }
    func setSnooze(minutes: Int) { snoozeMinutes = minutes }
    func onReminderResponse(_ handler: @escaping @MainActor (EventReminderResponse) async -> Void) {
        self.handler = handler
    }
    func respond(_ action: EventReminder.Action, _ reminder: EventReminder) async {
        await handler?(EventReminderResponse(action: action, reminder: reminder))
    }
    var titles: [String] { pending.values.map(\.title).sorted() }
}

/// Time a test moves by hand: every wait ends when ``finish()`` is called.
actor ManualPause {
    private(set) var asked: [Duration] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait(_ duration: Duration) async throws {
        asked.append(duration)
        await withCheckedContinuation { waiting.append($0) }
        try Task.checkCancellation()
    }

    /// Whether something waits like this, or soon does.
    func isAsked(_ matches: @Sendable (Duration) -> Bool) async -> Bool {
        for _ in 0..<500 {
            if asked.contains(where: matches) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    func finish() {
        let all = waiting
        waiting = []
        for continuation in all { continuation.resume() }
    }
}

@Suite("Reminders in the notification centre")
@MainActor
struct CalendarRemindersTests {
    @MainActor
    private final class Fixture {
        let events: ReminderFixture
        let center = FakeReminderCenter()
        let catalog: CalendarCatalog
        let settings: CalendarAlertSettings
        let pause = ManualPause()
        let system = NotificationCenter()
        let workspace = NotificationCenter()
        var now: Date
        var zone = "Europe/Berlin"
        var isSignedOut = false
        var opened: [SystemLink] = []
        var urls: [URL] = []
        private(set) lazy var reminders = makeReminders()

        init(logins: [String] = ["lorelai"]) async throws {
            events = try await ReminderFixture(logins: logins)
            catalog = await events.mirror.catalog()
            settings = CalendarAlertSettings(
                defaults: try #require(UserDefaults(suiteName: "ws58-\(UUID().uuidString)")))
            now = try events.date("2027-01-14 09:00")
        }

        private func makeReminders() -> CalendarReminders {
            let pause = pause
            let reminders = CalendarReminders(
                store: events.mirror.store,
                access: SignedInCalendars(catalog: catalog) { [weak self] in self?.isSignedOut ?? true },
                center: center,
                settings: settings, now: { [weak self] in self?.now ?? .distantPast },
                calendar: { [weak self] in (self?.zone).flatMap { try? GridFixture(zone: $0).calendar } ?? .current },
                pause: { try await pause.wait($0) })
            reminders.open = { [weak self] in self?.opened.append($0) }
            reminders.openURL = { [weak self] in self?.urls.append($0) }
            return reminders
        }

        func start() { reminders.start(system: system, workspace: workspace) }

        func stop() async {
            reminders.stop()
            await pause.finish()
        }
    }

    @Test func aSyncOrAnEditChangesThePlan() async throws {
        let f = try await Fixture()
        f.start()
        try await f.events.add("Tasting", ";TZID=Europe/Berlin:20270114T100000")
        #expect(await waitUntil { f.center.titles == ["Tasting"] })
        try await f.events.add("Tasting", ";TZID=Europe/Berlin:20270114T120000")
        let noon = try f.events.date("2027-01-14 11:45")
        #expect(await waitUntil { f.center.pending.values.map(\.fireDate) == [noon] })
        #expect(f.center.scheduled.count == 2)
        try await f.events.mirror.store.deleteCalendarObjects(hrefs: ["Tasting.ics"], calendarId: f.events.calendar)
        #expect(await waitUntil { f.center.pending.isEmpty })
        await f.stop()
    }

    @Test func mutingACalendarTakesItsRemindersAway() async throws {
        let f = try await Fixture()
        try await f.events.add("Tasting", ";TZID=Europe/Berlin:20270114T100000")
        f.start()
        #expect(await waitUntil { f.center.titles == ["Tasting"] })
        var row = try #require(try await f.events.mirror.store.calendar(id: f.events.calendar))
        row.isMuted = true
        try await f.events.mirror.store.upsert(calendar: row)
        #expect(await waitUntil { f.center.pending.isEmpty })
        await f.stop()
    }

    @Test func wakingAnotherZoneAndADayPlanAgain() async throws {
        let f = try await Fixture()
        try await f.events.add("Wake up", ":20270115T073000", ReminderFixture.alarm("TRIGGER:PT0S"))
        try await f.events.add("Sunday", ";TZID=Europe/Berlin:20270117T100000")
        f.start()
        #expect(await waitUntil { f.center.titles == ["Wake up"] })
        f.zone = "America/New_York"
        f.system.post(name: .NSSystemTimeZoneDidChange, object: nil)
        let there = try f.events.date("2027-01-15 07:30", zone: f.zone)
        #expect(await waitUntil { f.center.pending.values.map(\.fireDate) == [there] })

        f.zone = "Europe/Berlin"
        f.now = try f.events.date("2027-01-15 12:00")
        f.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(await waitUntil { f.center.titles.contains("Sunday") })

        // The daily one.
        try await f.events.add("Monday", ";TZID=Europe/Berlin:20270118T100000")
        #expect(await f.pause.isAsked { $0 == .seconds(86_400) })
        f.now = try f.events.date("2027-01-16 12:00")
        await f.pause.finish()
        #expect(await waitUntil { f.center.titles.contains("Monday") })
        await f.stop()
    }

    @Test func aPlanThatWasCutShortIsMadeAgainSooner() async throws {
        let f = try await Fixture()
        try await f.events.add(
            "Bell", ":20270114T000000Z", ReminderFixture.alarm("TRIGGER:PT0S"), ["RRULE:FREQ=MINUTELY;INTERVAL=10"])
        f.start()
        #expect(await waitUntil { f.center.pending.count == ReminderPlanner.limit })
        #expect(await f.pause.isAsked { $0 < .seconds(6 * 3_600) })
        await f.stop()
    }

    @Test func signingOutTakesTheRemindersOfThatLogin() async throws {
        let f = try await Fixture(logins: ["lorelai", "rory"])
        let yale = try await f.events.mirror.calendar("Yale", login: 1)
        try await f.events.add("Tasting", ";TZID=Europe/Berlin:20270114T100000")
        try await f.events.add("Seminar", ";TZID=Europe/Berlin:20270114T130000", to: yale)
        f.start()
        #expect(await waitUntil { f.center.titles == ["Seminar", "Tasting"] })
        f.center.delivered = Array(f.center.pending.values)

        // The rows stay: the user kept the local copy.
        let first = f.events.mirror.logins[0]
        f.catalog.watch([(first.sessionId, first.identity)])
        await f.reminders.replan()
        #expect(f.center.titles == ["Tasting"])
        #expect(f.center.delivered.map(\.title) == ["Tasting"])

        f.catalog.watch([])
        f.isSignedOut = true
        await f.reminders.replan()
        #expect(f.center.pending.isEmpty)
        #expect(f.center.delivered.isEmpty)
        await f.stop()
    }

    /// At a launch the Keychain answers last. Until then what macOS holds is right.
    @Test func beforeTheLoginsAreKnownNothingIsRemoved() async throws {
        let f = try await Fixture()
        try await f.events.add("Tasting", ";TZID=Europe/Berlin:20270114T100000")
        await f.center.schedule(try #require(try await f.events.plan(at: "2027-01-14 09:00").upcoming.first))
        f.catalog.watch([])
        await f.reminders.replan()
        #expect(f.center.titles == ["Tasting"])
        #expect(f.center.removed.isEmpty)
    }

    @Test func theOptions() async throws {
        let f = try await Fixture()
        try await f.events.add("Tasting", ";TZID=Europe/Berlin:20270114T100000")
        #expect(f.settings.showsReminders && !f.settings.isQuietDuringMeetings)
        f.start()
        #expect(await waitUntil { f.center.titles == ["Tasting"] })
        #expect(f.center.snoozeMinutes == 10)
        f.settings.snoozeMinutes = 30
        #expect(await waitUntil { f.center.snoozeMinutes == 30 })
        f.settings.showsReminders = false
        #expect(await waitUntil { f.center.pending.isEmpty })
        f.settings.showsReminders = true
        #expect(await waitUntil { f.center.titles == ["Tasting"] })
        await f.stop()
    }

    // MARK: Actions

    @Test func snoozeRingsAgainAndSurvivesTheNextPlan() async throws {
        let f = try await Fixture()
        try await f.events.add("Tasting", ";TZID=Europe/Berlin:20270114T100000")
        f.start()
        #expect(await waitUntil { f.center.titles == ["Tasting"] })
        let reminder = try #require(f.center.pending.values.first)
        // macOS showed it.
        f.now = reminder.fireDate
        f.center.pending = [:]
        await f.center.respond(.snooze, reminder)
        let expected = reminder.fireDate.addingTimeInterval(600)
        #expect(f.center.pending.values.map(\.fireDate) == [expected])
        await f.reminders.replan()
        #expect(f.center.pending.values.map(\.fireDate) == [expected])
        #expect(f.center.removed.isEmpty)
        await f.stop()
    }

    @Test func theOtherActions() async throws {
        let f = try await Fixture()
        let store = f.events.mirror.store
        let identity = f.events.mirror.logins[0].identity
        let account = try #require(
            try await store.upsert(accounts: [
                AccountWrite(
                    identity: identity, remoteId: 1, name: "Lorelai", emailAddress: CalendarMirrorFixture.ownAddress)
            ]).first)
        let inbox = try #require(
            try await store.upsert(
                mailboxes: [
                    MailboxWrite(
                        accountId: account.id, remoteId: 1, name: "INBOX", displayName: "Inbox", specialRole: "inbox")
                ],
                accountId: account.id
            ).first)
        let message = try #require(
            try await store.upsert(envelopes: [
                EnvelopeWrite(remoteId: 1, mailboxId: inbox.id, accountId: account.id, sentAt: 1, syncedAt: 1)
            ]).first)
        try await store.upsert(
            body: MessageBodyWrite(
                fetchedAt: 1, plainBody: "",
                schedulingJSON:
                    #"[{"method":"REQUEST","contents":"BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\n"#
                    + #"UID:Tasting\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"}]"#
            ),
            for: message)
        try await f.events.add(
            "Tasting", ";TZID=Europe/Berlin:20270114T100000", ReminderFixture.alarm,
            [
                "CONFERENCE:https://call.example.org/x", "ORGANIZER:mailto:sookie@example.invalid",
                "ATTENDEE;PARTSTAT=ACCEPTED:mailto:\(CalendarMirrorFixture.ownAddress)",
            ])
        f.start()
        #expect(await waitUntil { f.center.titles == ["Tasting"] })
        let reminder = try #require(f.center.pending.values.first)
        #expect(reminder.actions == EventReminder.Action.allCases)
        for action in EventReminder.Action.allCases where action != .snooze { await f.center.respond(action, reminder) }
        #expect(f.urls.map(\.absoluteString) == ["https://call.example.org/x"])
        let late = try #require(reminder.lateReply)
        #expect(
            f.opened == [
                .event(id: reminder.occurrence.objectId, recurrenceID: "20270114T090000Z"), .message(message),
                .composeFrom(accountId: account.id, mailto: late.mailto),
            ])

        // What is read back from the notification database is not trusted.
        var changed = reminder
        changed.joinURL = URL(string: "file:///Applications")
        await f.center.respond(.join, changed)
        #expect(f.urls.count == 1)
        await f.stop()
    }

    // MARK: macOS's side

    @Test func aRequestIsAMomentAndCarriesTheReminder() async throws {
        let f = try await Fixture()
        try await f.events.add("Tasting", ";TZID=Europe/Berlin:20270114T100000")
        let reminder = try #require(try await f.events.plan(at: "2027-01-14 09:00").upcoming.first)
        let request = try SystemNotificationCenter.request(for: reminder)
        let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
        #expect(trigger.dateComponents.date == reminder.fireDate)
        #expect(trigger.dateComponents.timeZone == .gmt)
        #expect(!trigger.repeats)
        #expect(request.identifier == reminder.identifier)
        let info = request.content.userInfo
        #expect(PropertyListSerialization.propertyList(info, isValidFor: .binary))
        #expect(SystemNotificationCenter.reminder(in: info) == reminder)

        let categories = SystemNotificationCenter.categories(snoozeMinutes: 10)
        let category = try #require(categories.first { $0.identifier == request.content.categoryIdentifier })
        #expect(category.actions.map(\.title) == ["Snooze for 10 Minutes", "Open"])
        #expect(category.hiddenPreviewsBodyPlaceholder == "Event reminder")
        for action in category.actions {
            #expect(
                SystemNotificationCenter.reminderResponse(actionIdentifier: action.identifier, userInfo: info) != nil)
        }
        #expect(
            SystemNotificationCenter.reminderResponse(
                actionIdentifier: UNNotificationDefaultActionIdentifier, userInfo: info)?.action == .open)
        #expect(
            SystemNotificationCenter.reminderResponse(
                actionIdentifier: UNNotificationDismissActionIdentifier, userInfo: info) == nil)
        // Every list of actions has its category, beside mail's four.
        #expect(categories.count == 4 + 8)
    }

    /// The server's own reminder comes from the app `dav`.
    @Test func theServersReminderIsNotShownAsWell() throws {
        let json = #"""
            {"notification_id":7,"app":"dav","user":"admin","datetime":"2027-01-14T08:45:00+00:00",
             "object_type":"dav","object_id":"a","subject":"Tasting (in 15 minutes)","message":"","link":"","icon":""}
            """#
        let notification = try JSONDecoder().decode(ServerNotification.self, from: Data(json.utf8))
        #expect(MailServerNotice(notification) == nil)
    }
}
