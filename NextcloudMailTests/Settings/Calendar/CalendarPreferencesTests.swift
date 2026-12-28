// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// What the user chooses about the calendar: that it lasts, that the web client hears of it, and what
/// it changes.
@Suite("Calendar preferences")
@MainActor
struct CalendarPreferencesTests {
    /// Every choice, how the server spells it, and nothing but that.
    private struct Choice: Sendable, CustomTestStringConvertible {
        let setting: CalendarSetting
        let value: String
        let change: @Sendable (inout CalendarPreferences) -> Void
        var testDescription: String { "\(setting.rawValue)=\(value)" }
    }

    private nonisolated static let choices: [Choice] = [
        Choice(setting: .showWeekends, value: "no") { $0.display.showsWeekends = false },
        Choice(setting: .showWeekNumbers, value: "yes") { $0.display.showsWeekNumbers = true },
        Choice(setting: .eventLimit, value: "no") { $0.display.limitsEvents = false },
        Choice(setting: .slotDuration, value: "00:05:00") { $0.display.density = .fiveMinutes },
        Choice(setting: .slotDuration, value: "01:00:00") { $0.display.density = .sixtyMinutes },
        Choice(setting: .showDeclined, value: "no") { $0.display.events.showsDeclined = false },
        Choice(setting: .showTasks, value: "no") { $0.display.events.showsTasks = false },
        Choice(setting: .showCompletedTasks, value: "no") { $0.display.events.showsCompletedTasks = false },
        Choice(setting: .timeZone, value: "Asia/Tokyo") { $0.timeZone = TimeZone(identifier: "Asia/Tokyo") },
        Choice(setting: .defaultReminderPartDay, value: "-900") { $0.reminder = -900 },
        Choice(setting: .defaultReminderPartDay, value: "0") { $0.reminder = 0 },
        Choice(setting: .defaultReminderFullDay, value: "32400") { $0.allDayReminder = 32_400 },
        Choice(setting: .attachmentsFolder, value: "/Work/Events") { $0.attachmentsFolder = "/Work/Events" },
    ]

    private func shell(
        _ mirror: CalendarMirrorFixture, apps: [String] = ["calendar"]
    ) async throws -> CalendarShell {
        for login in mirror.logins {
            try await mirror.store.save(
                serverSnapshot: ServerSnapshotRecord(
                    loginId: login.id, serverVersion: "36.0.0", apps: apps, checkedAt: 0))
        }
        let shell = CalendarShell(store: mirror.store, clock: mirror.clock)
        shell.catalog.watch(mirror.logins.map { ($0.sessionId, $0.identity) })
        #expect(await waitUntil { shell.catalog.isLoaded && shell.catalog.hasCalendars })
        if apps.contains("calendar") {
            #expect(await waitUntil { shell.webLogins.count == mirror.logins.count })
        }
        return shell
    }

    private func queued(_ mirror: CalendarMirrorFixture, login: Int = 0) async throws -> [String: String] {
        let rows = try await mirror.store.pendingOperations(loginId: mirror.logins[login].id)
        return try rows.reduce(into: [:]) { result, row in
            #expect(row.kind == OperationKind.calendarSetting.rawValue)
            let json = try #require(
                try JSONSerialization.jsonObject(with: Data(row.payloadJSON.utf8)) as? [String: Any])
            let intent = try #require(json["intent"] as? [String: Any])
            result[try #require(intent["key"] as? String)] = intent["value"] as? String
        }
    }

    // MARK: Lasting

    @Test("a choice is there at once, after a relaunch, and queued by itself", arguments: choices)
    private func lasting(_ choice: Choice) async throws {
        let mirror = try await CalendarMirrorFixture()
        try await mirror.calendar("Inn")
        let shell = try await shell(mirror)
        var expected = CalendarPreferences()
        choice.change(&expected)
        shell.change(choice.change)
        #expect(shell.preferences == expected && expected != CalendarPreferences())
        await shell.settleChoices()
        #expect(try await queued(mirror) == [choice.setting.rawValue: choice.value])

        let next = try await self.shell(mirror)
        await next.load()
        #expect(next.preferences == expected)
        // Reading it back sends nothing, and neither does choosing it once more.
        next.change(choice.change)
        await next.settleChoices()
        #expect(try await mirror.store.pendingOperations(loginId: mirror.logins[0].id).count == 1)
        // And back.
        next.change { $0 = CalendarPreferences() }
        await next.settleChoices()
        let last = try await self.shell(mirror)
        await last.load()
        #expect(last.preferences == CalendarPreferences())
    }

    @Test("the defaults are the web client's")
    func defaults() {
        #expect(
            CalendarPreferences().values == [
                .showWeekends: "yes", .showWeekNumbers: "no", .eventLimit: "yes", .slotDuration: "00:30:00",
                .showDeclined: "yes", .showTasks: "yes", .showCompletedTasks: "yes", .timeZone: "automatic",
                .defaultReminderPartDay: "none", .defaultReminderFullDay: "none", .attachmentsFolder: "/Calendar",
            ])
        let odd = CalendarPreferences([
            .slotDuration: "00:07:00", .timeZone: "Mars/Olympus", .defaultReminderPartDay: "soon",
            .attachmentsFolder: "nowhere",
        ])
        #expect(odd == CalendarPreferences())
    }

    @Test("every login's web client follows, and one without the Calendar app is left alone")
    func whoIsTold() async throws {
        let two = try await CalendarMirrorFixture(logins: ["lorelai", "rory"])
        try await two.calendar("Inn")
        try await two.calendar("Yale", login: 1)
        let shell = try await shell(two)
        shell.change { $0.display.showsWeekends = false }
        await shell.settleChoices()
        #expect(try await queued(two) == ["showWeekends": "no"])
        #expect(try await queued(two, login: 1) == ["showWeekends": "no"])

        let bare = try await CalendarMirrorFixture()
        try await bare.calendar("Inn")
        let without = try await self.shell(bare, apps: [])
        #expect(without.webLogins.isEmpty)
        without.change { $0.display.showsWeekends = false }
        await without.settleChoices()
        #expect(try await queued(bare).isEmpty)
        let next = try await self.shell(bare, apps: [])
        await next.load()
        #expect(!next.display.showsWeekends)
    }

    @Test("quick changes are kept in their order")
    func order() async throws {
        let mirror = try await CalendarMirrorFixture()
        try await mirror.calendar("Inn")
        let shell = try await shell(mirror)
        for density in CalendarGridConfiguration.Density.allCases { shell.change { $0.display.density = density } }
        await shell.settleChoices()
        let next = try await self.shell(mirror)
        await next.load()
        #expect(next.display.density == .sixtyMinutes)
    }

    @Test("the view is told to the web under its name there; one it does not have is not")
    func view() async throws {
        let mirror = try await CalendarMirrorFixture()
        try await mirror.calendar("Inn")
        let shell = try await shell(mirror)
        shell.view.show(.week)
        await shell.settleChoices()
        #expect(try await queued(mirror) == ["view": "timeGridWeek"])
        let next = try await self.shell(mirror)
        await next.load()
        await next.settleChoices()
        #expect(next.view.mode == .week)
        #expect(try await mirror.store.pendingOperations(loginId: mirror.logins[0].id).count == 1)
        next.view.show(.yearList)
        await next.settleChoices()
        #expect(try await mirror.store.pendingOperations(loginId: mirror.logins[0].id).count == 1)
    }

    // MARK: What they change

    @Test("declined events and tasks go from the calendar, and with them the panel and the search")
    func whatIsShown() async throws {
        let fixture = try await CalendarEditingFixture()
        let hour = ["DTSTART:20270114T090000Z", "DTEND:20270114T100000Z"]
        try await fixture.mirror.add(
            "a", hour + ["SUMMARY:Declined", "ATTENDEE;PARTSTAT=DECLINED:mailto:\(CalendarMirrorFixture.ownAddress)"],
            to: fixture.calendar)
        try await fixture.mirror.add("b", hour + ["SUMMARY:Open"], to: fixture.calendar, component: "VTODO")
        try await fixture.mirror.add(
            "c", hour + ["SUMMARY:Done", "STATUS:COMPLETED"], to: fixture.calendar, component: "VTODO")
        try await fixture.mirror.add("d", ["SUMMARY:Some day"], to: fixture.calendar, component: "VTODO")
        let shell = fixture.shell
        let tasks = shell.tasks
        #expect(await waitUntil { !tasks.tasks.isEmpty })
        #expect(shell.hasUnscheduledTasks)

        func shown() async throws -> [String] {
            try await fixture.mirror.snapshot("2027-01-14", "2027-01-15", options: shell.display.events).items
                .map(\.title).sorted()
        }
        #expect(try await shown() == ["Declined", "Done", "Open"])
        shell.change { $0.display.events.showsDeclined = false }
        #expect(try await shown() == ["Done", "Open"])
        shell.change { $0.display.events.showsCompletedTasks = false }
        #expect(try await shown() == ["Open"])
        shell.change { $0.display.events.showsTasks = false }
        #expect(try await shown().isEmpty)
        #expect(!shell.hasUnscheduledTasks)

        let search = shell.makeSearch()
        let terms = try #require(CalendarSearchTerms("open declined"))
        let now = shell.clock.now
        search.show(EventSearch.Query(terms, in: shell)) { now }
        #expect(await waitUntil { search.hits.map(\.item.title) == ["Declined"] })
        shell.change { $0.display.events.showsTasks = true }
        search.show(EventSearch.Query(terms, in: shell)) { now }
        #expect(await waitUntil { search.hits.count == 2 })
    }

    @Test("a new event has the default reminder, unless its calendar has one of its own")
    func reminders() async throws {
        let fixture = try await EventEditorFixture()
        try await fixture.store.save(
            serverSnapshot: ServerSnapshotRecord(
                loginId: fixture.mirror.logins[0].id, serverVersion: "36.0.0", apps: ["calendar"], checkedAt: 0))
        var services = fixture.services
        services.preferences = { [shell = fixture.shell] in shell.preferences }
        func new() async throws -> EventEditorModel {
            try #require(
                try await EventEditorModel.new(EventSeed(), day: fixture.shell.clock.today, services: services))
        }
        #expect(try await new().draft.reminders.isEmpty)
        fixture.shell.change {
            $0.reminder = -900
            $0.allDayReminder = 32_400
        }
        let model = try await new()
        #expect(model.draft.reminders.map(\.secondsFromStart) == [-900])
        #expect(model.draft.reminders.map(\.isDefault) == [true])
        model.setAllDay(true)
        #expect(model.draft.reminders.map(\.secondsFromStart) == [32_400])

        var inn = try #require(try await fixture.store.calendar(id: fixture.inn))
        inn.defaultAlarmPartDay = -3_600
        try await fixture.store.upsert(calendar: inn)
        #expect(try await new().draft.reminders.map(\.secondsFromStart) == [-3_600])
    }

    @Test("the simple editor's switch reaches the web, from the editor's own menu too")
    func simpleEditor() async throws {
        let mirror = try await CalendarMirrorFixture()
        try await mirror.calendar("Inn")
        let shell = try await shell(mirror)
        let center = EventEditorCenter(shell: shell, mirror: mirror.store)
        center.setSkipsQuickEditor(true)
        await shell.settleChoices()
        #expect(try await queued(mirror) == ["skipPopover": "yes"])
        let next = EventEditorCenter(shell: shell, mirror: mirror.store)
        await next.load()
        #expect(next.skipsQuickEditor)
    }
}
