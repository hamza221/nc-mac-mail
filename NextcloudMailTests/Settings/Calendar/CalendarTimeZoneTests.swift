// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// The calendar in a zone the user chose, on a Mac in Berlin.
@Suite("Calendar time zone")
@MainActor
struct CalendarTimeZoneTests {
    @MainActor
    private final class Mac {
        var now: Date
        var calendar: Calendar
        let center = NotificationCenter()
        let pause = ManualPause()
        private(set) lazy var clock = makeClock()

        private func makeClock() -> CalendarClock {
            let pause = pause
            return CalendarClock(
                now: { [unowned self] in now }, system: { [unowned self] in calendar }, center: center,
                pause: { try await pause.wait($0) })
        }

        init(_ now: String, zone: String = "Europe/Berlin") throws {
            let grid = try GridFixture(zone: zone)
            self.now = try grid.date(now)
            calendar = grid.calendar
        }

        func travel(to zone: String) throws {
            calendar = try GridFixture(zone: zone).calendar
            center.post(name: .NSSystemTimeZoneDidChange, object: nil)
        }
    }

    private static func zone(_ name: String) throws -> TimeZone { try #require(TimeZone(identifier: name)) }

    @Test("a chosen zone stays when the Mac travels, and automatic goes along")
    func travelling() throws {
        let mac = try Mac("2027-01-14 10:00")
        let clock = mac.clock
        clock.setZone(try Self.zone("Asia/Tokyo"))
        #expect(clock.timeZone.identifier == "Asia/Tokyo" && clock.calendar.firstWeekday == 2)
        #expect(clock.systemTimeZone.identifier == "Europe/Berlin")
        try mac.travel(to: "America/New_York")
        #expect(clock.timeZone.identifier == "Asia/Tokyo")
        clock.setZone(nil)
        #expect(clock.timeZone.identifier == "America/New_York")
        try mac.travel(to: "Europe/Berlin")
        #expect(clock.timeZone.identifier == "Europe/Berlin")
    }

    @Test("today changes at the chosen zone's midnight, which the system does not announce")
    func midnight() async throws {
        // 23:30 in Tokyo.
        let mac = try Mac("2027-01-14 15:30")
        let clock = mac.clock
        let view = CalendarViewState(clock: clock, mode: .day)
        clock.setZone(try Self.zone("Asia/Tokyo"))
        #expect(clock.today == CivilDay(year: 2027, month: 1, day: 14))
        #expect(await mac.pause.isAsked { $0 == .seconds(1_800) })

        // It woke a moment early: another second, and not a loop.
        mac.now = try GridFixture(zone: "Asia/Tokyo").date("2027-01-14 23:59").addingTimeInterval(59.9)
        await mac.pause.finish()
        #expect(await mac.pause.isAsked { $0 == .seconds(1) })
        #expect(clock.today.day == 14)

        mac.now = try GridFixture(zone: "Asia/Tokyo").date("2027-01-15 00:00")
        await mac.pause.finish()
        #expect(await waitUntil { clock.today == CivilDay(year: 2027, month: 1, day: 15) })
        #expect(view.date == mac.now)
        // And the next one.
        #expect(await mac.pause.isAsked { $0 == .seconds(86_400) })
        clock.setZone(nil)
        #expect(clock.today.day == 14)
        await mac.pause.finish()
    }

    @Test("a midnight in the night the clocks change comes an hour early or late")
    func midnightAcrossTheChange() async throws {
        let mac = try Mac("2027-03-14 06:00")
        // 00:00 in New York, and the day has 23 hours.
        mac.clock.setZone(try Self.zone("America/New_York"))
        #expect(mac.clock.today == CivilDay(year: 2027, month: 3, day: 14))
        #expect(await mac.pause.isAsked { $0 == .seconds(23 * 3_600) })
        await mac.pause.finish()
    }

    @Test("a time moves with the clocks of the zone it is shown in, and an all-day event does not move")
    func acrossTheChange() async throws {
        let fixture = try await CalendarEditingFixture()
        // Weekly at 10:00 in Berlin. New York changes on 14 March, Berlin two weeks later.
        try await fixture.mirror.add(
            "a",
            [
                "SUMMARY:Call", "DTSTART;TZID=Europe/Berlin:20270311T100000", "DURATION:PT1H",
                "RRULE:FREQ=WEEKLY;COUNT=4",
            ], to: fixture.calendar)
        try await fixture.mirror.add(
            "b", ["SUMMARY:Fair", "DTSTART;VALUE=DATE:20270314", "DTEND;VALUE=DATE:20270315"], to: fixture.calendar)
        let shell = fixture.shell
        let source = shell.makeSource()
        func show(_ mode: CalendarGridMode = .month) -> [CalendarGridItem] {
            let configuration = shell.display.configuration(shell.clock.calendar)
            source.show(
                CalendarEventsQuery(
                    interval: CalendarGridDates(configuration).interval(for: mode, containing: shell.view.date),
                    timeZone: shell.clock.timeZone, logins: shell.catalog.logins, options: shell.display.events))
            return source.snapshot.items
        }
        func times() -> [String] {
            let labels = CalendarGridLabels(calendar: shell.clock.calendar, locale: Locale(identifier: "en_GB"))
            return source.snapshot.items.filter { $0.title == "Call" }.sorted { $0.start < $1.start }
                .map { "\(shell.clock.day(of: $0.start).day) \(labels.time($0.start))" }
        }
        shell.view.show(CivilDay(year: 2027, month: 3, day: 14))
        _ = show()
        #expect(await waitUntil { times() == ["11 10:00", "18 10:00", "25 10:00", "1 10:00"] })

        shell.change { $0.timeZone = TimeZone(identifier: "America/New_York") }
        _ = show()
        #expect(await waitUntil { times() == ["11 04:00", "18 05:00", "25 05:00", "1 04:00"] })
        // The same day, 23 hours long there. The times above are moments, and true before the new snapshot.
        func fair() -> CalendarGridItem? { source.snapshot.items.first { $0.title == "Fair" } }
        let day = CivilDay(year: 2027, month: 3, day: 14)
        #expect(await waitUntil { fair().map { shell.clock.day(of: $0.start) } == day })
        let shown = try #require(fair())
        #expect(shown.end.timeIntervalSince(shown.start) == 23 * 3_600)
        #expect(shell.view.title(locale: Locale(identifier: "en_GB")).contains("March 2027"))
        #expect(shell.clock.day(of: shell.view.anchor) == CivilDay(year: 2027, month: 3, day: 14))
        source.stop()
    }

    @Test("a new event starts in the chosen zone, and an old one is read on its clock")
    func editor() async throws {
        let fixture = try await EventEditorFixture()
        fixture.shell.change { $0.timeZone = TimeZone(identifier: "Asia/Tokyo") }
        let new = try await fixture.new()
        #expect(new.draft.times.startZone == .named("Asia/Tokyo"))
        // 10:40 in Berlin is 18:40 there, so the next full hour is 19:00.
        #expect(new.draft.times.start == (try EventEditorFixture.reading("2027-01-14 19:00")))
        let id = try await fixture.mirror.add(
            "a", ["DTSTART;TZID=Europe/Berlin:20270114T100000", "DURATION:PT1H", "SUMMARY:Call"], to: fixture.inn)
        let old = try await fixture.open(id)
        let text = EventEditorText(calendar: fixture.shell.clock.calendar, locale: Locale(identifier: "en_GB"))
        #expect(text.hasOtherZone(old.draft.times))
        #expect(text.whenHere(old.draft.times, zones: old.zones).contains("18:00"))
    }

    @Test("mail says when an invitation is, and reads a date, on the calendar's clock")
    func mail() async throws {
        let mirror = try await CalendarMirrorFixture()
        let shell = CalendarShell(store: mirror.store, clock: mirror.clock)
        shell.change { $0.timeZone = TimeZone(identifier: "Asia/Tokyo") }
        let grid = try GridFixture()
        let (start, end) = (try grid.date("2027-01-14 10:00"), try grid.date("2027-01-14 11:00"))
        #expect(shell.when(Locale(identifier: "en_GB")).full(start, end, isAllDay: false).contains("18:00"))
        let finder = MessageDateFinder(sentAt: start, now: start, timeZone: shell.clock.timeZone)
        let found = try #require(finder.date(in: "Shall we meet on 20 January 2027 at 10:00?"))
        #expect(found.start == (try GridFixture(zone: "Asia/Tokyo").date("2027-01-20 10:00")))
        let task = TaskDraft(title: "Order wine", note: "", due: end, isAllDay: true)
            .calendar(zone: shell.clock.timeZone)
        #expect(task.lines("DUE") == ["DUE;VALUE=DATE:20270114"])
    }

    @Test("reminders are planned again: all-day ones ring on the chosen clock, and say its time")
    func reminders() async throws {
        let mirror = try await CalendarMirrorFixture()
        let inn = try await mirror.calendar("Inn")
        let alarm = { (trigger: String) in
            ["BEGIN:VALARM", "ACTION:DISPLAY", "TRIGGER:\(trigger)", "END:VALARM"]
        }
        try await mirror.add(
            "a", ["SUMMARY:Fair", "DTSTART;VALUE=DATE:20270115", "DTEND;VALUE=DATE:20270116"] + alarm("PT9H"), to: inn)
        try await mirror.add(
            "b",
            ["SUMMARY:Call", "DTSTART;TZID=Europe/Berlin:20270115T100000", "DURATION:PT1H"] + alarm("-PT15M"), to: inn)
        let (clock, center, pause) = (mirror.clock, FakeReminderCenter(), ManualPause())
        let catalog = await mirror.catalog()
        let now = clock.now
        let reminders = CalendarReminders(
            store: mirror.store, access: SignedInCalendars(catalog: catalog) { false }, center: center,
            settings: CalendarAlertSettings(
                defaults: try #require(UserDefaults(suiteName: "ws59-\(UUID().uuidString)"))),
            now: { now }, calendar: { clock.calendar }, pause: { try await pause.wait($0) })
        reminders.start(system: NotificationCenter(), workspace: NotificationCenter())
        func reminder(_ title: String) -> EventReminder? { center.pending.values.first { $0.title == title } }
        let berlin = try GridFixture()
        let nine = try berlin.date("2027-01-15 09:00")
        #expect(await waitUntil { reminder("Fair")?.fireDate == nine && reminder("Call") != nil })
        let ringing = reminder("Call")?.fireDate

        clock.setZone(try Self.zone("America/New_York"))
        let there = try GridFixture(zone: "America/New_York").date("2027-01-15 09:00")
        #expect(await waitUntil { reminder("Fair")?.fireDate == there })
        #expect(await waitUntil { reminder("Call")?.body.contains("4:00") == true })
        // A moment is a moment.
        #expect(reminder("Call")?.fireDate == ringing)
        reminders.stop()
        await pause.finish()
    }

    @Test("the widgets show the chosen zone, also while the app is closed")
    func widgets() async throws {
        let berlin = try GridFixture()
        func event(_ start: String, _ end: String, isAllDay: Bool = false) throws -> WidgetSnapshot.Event {
            let grid = try GridFixture(zone: isAllDay ? "GMT" : "Europe/Berlin")
            return WidgetSnapshot.Event(
                objectId: 1, recurrenceID: start, title: isAllDay ? "Fair" : "Call", location: nil,
                start: Int64(try grid.date(start).timeIntervalSince1970),
                end: Int64(try grid.date(end).timeIntervalSince1970), isAllDay: isAllDay, color: "#0082C9",
                calendar: "Inn")
        }
        let events = [
            try event("2027-01-14 18:00", "2027-01-14 19:00"), try event("2027-01-15", "2027-01-16", isAllDay: true),
        ]
        let file = FileManager.default.temporaryDirectory.appending(path: "ws59-\(UUID().uuidString)/snapshot.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let writer = WidgetSnapshotWriter(fileURL: file, reload: {})
        #expect(await writer.update(events: events))
        // Only the zone is another, and that is a reason to write.
        #expect(await writer.update(events: events, fixedZone: "Asia/Tokyo"))
        #expect(await !writer.update(events: events, fixedZone: "Asia/Tokyo"))
        await writer.update(important: [], unread: [], unreadCount: 1)
        let snapshot = try #require(WidgetSnapshot.read(from: file))
        #expect(snapshot.timeZone == "Asia/Tokyo")

        // 23:00 in Tokyo, 15:00 on this Mac.
        let now = try berlin.date("2027-01-14 15:00")
        let content = CalendarWidgetContent(
            snapshot, now: now, calendar: berlin.calendar, locale: Locale(identifier: "en_GB"))
        #expect(content.rows.map(\.when) == ["Tomorrow", "Tomorrow, 02:00"])
        let moments = CalendarWidgetContent.moments(snapshot, now: now, calendar: berlin.calendar)
        #expect(moments.dropFirst().first == (try GridFixture(zone: "Asia/Tokyo").date("2027-01-15")))
        // Back to the Mac's.
        #expect(await writer.update(events: events))
        #expect(WidgetSnapshot.read(from: file)?.timeZone == nil)
    }
}
