// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import Testing

@testable import NextcloudMail

/// Days, today and what survives a relaunch.
@Suite("Calendar shell state")
@MainActor
struct CalendarShellStateTests {
    // MARK: Days

    @Test("a day is the same date in every zone")
    func civilDay() throws {
        let day = CivilDay(year: 2027, month: 1, day: 14)
        for name in ["Pacific/Auckland", "America/Los_Angeles", "UTC"] {
            let zone = try #require(TimeZone(identifier: name))
            #expect(CivilDay(day.start(in: zone), in: zone) == day)
        }
        // Midnight does not exist on this day in Beirut: the clocks go from 00:00 to 01:00.
        let beirut = try #require(TimeZone(identifier: "Asia/Beirut"))
        let spring = CivilDay(year: 2027, month: 3, day: 28)
        #expect(CivilDay(spring.start(in: beirut), in: beirut) == spring)
        #expect(day < spring)
        #expect(try JSONDecoder().decode(CivilDay.self, from: JSONEncoder().encode(day)) == day)
    }

    /// A clock whose time, zone and first weekday the test moves.
    private final class System {
        var now: Date
        var calendar: Calendar
        let center = NotificationCenter()

        init(_ grid: GridFixture, _ now: String) throws {
            self.now = try grid.date(now)
            calendar = grid.calendar
        }

        func clock() -> CalendarClock {
            CalendarClock(now: { self.now }, system: { self.calendar }, center: center)
        }
    }

    @Test("at midnight a surface on today moves on, and one on a chosen day stays")
    func midnight() throws {
        let grid = try GridFixture()
        let system = try System(grid, "2027-01-14 23:59")
        let clock = system.clock()
        let view = CalendarViewState(clock: clock, mode: .day)
        let focus = AgendaFocus(clock: clock)
        let chosen = CalendarViewState(clock: clock, mode: .day)
        chosen.show(CivilDay(year: 2027, month: 1, day: 13))
        // Opened on the day that happened to be today.
        view.show(CivilDay(year: 2027, month: 1, day: 14))

        system.now = try grid.date("2027-01-15 00:00")
        system.center.post(name: .NSCalendarDayChanged, object: nil)
        #expect(clock.today == CivilDay(year: 2027, month: 1, day: 15))
        #expect(view.date == system.now && focus.date == system.now)
        #expect(clock.day(of: chosen.anchor) == CivilDay(year: 2027, month: 1, day: 13))
    }

    @Test("another time zone keeps the chosen date, and the first weekday is the system's")
    func zoneAndWeekday() throws {
        let system = try System(try GridFixture(), "2027-01-14 03:00")
        let clock = system.clock()
        let view = CalendarViewState(clock: clock, mode: .week)
        view.show(CivilDay(year: 2027, month: 1, day: 20))

        let west = try GridFixture(zone: "America/Los_Angeles", firstWeekday: 1)
        system.calendar = west.calendar
        system.center.post(name: .NSSystemTimeZoneDidChange, object: nil)
        // 03:00 in Berlin is still yesterday there.
        #expect(clock.today == CivilDay(year: 2027, month: 1, day: 13))
        #expect(view.date == (try west.date("2027-01-20")))
        #expect(clock.calendar.firstWeekday == 1)
    }

    // MARK: The full view

    @Test(
        "a page is the view's own length",
        arguments: [
            (CalendarGridMode.day, CivilDay(year: 2027, month: 1, day: 15)),
            (.week, CivilDay(year: 2027, month: 1, day: 21)), (.month, CivilDay(year: 2027, month: 2, day: 14)),
            (.list, CivilDay(year: 2027, month: 2, day: 14)), (.year, CivilDay(year: 2028, month: 1, day: 14)),
            (.yearList, CivilDay(year: 2028, month: 1, day: 14)),
        ])
    func paging(mode: CalendarGridMode, expected: CivilDay) throws {
        let clock = try CalendarMirrorFixture.clock(at: "2027-01-14 10:40")
        let view = CalendarViewState(clock: clock, mode: mode)
        view.step(by: 1)
        #expect(clock.day(of: view.anchor) == expected)
        view.step(by: -1)
        #expect(view.anchor == .today)
    }

    @Test(
        "the title names what is on screen",
        arguments: [
            (CalendarGridMode.day, "Thursday 14 January 2027"), (.week, "11–17 January 2027"), (.month, "January 2027"),
            (.list, "January 2027"), (.year, "2027"), (.yearList, "January–December 2027"),
        ])
    func titles(mode: CalendarGridMode, expected: String) throws {
        let view = CalendarViewState(clock: try CalendarMirrorFixture.clock(at: "2027-01-14 10:40"), mode: mode)
        // Spaces around the dash and commas are the locale data's, which changes between systems.
        func plain(_ text: String) -> String {
            text.filter { $0 != "," }.replacingOccurrences(of: #"\s*–\s*"#, with: "–", options: .regularExpression)
        }
        #expect(plain(view.title(locale: Locale(identifier: "en_GB"))) == expected)
    }

    @Test("the button opens the panel's day, and going back leaves the panel alone")
    func opensOnThePanelsDay() async throws {
        let store = try MailStore.inMemory()
        let shell = CalendarShell(store: store, clock: try CalendarMirrorFixture.clock(at: "2027-01-14 10:40"))
        let navigation = NavigationState(store: store)
        let day = CivilDay(year: 2027, month: 1, day: 20)
        shell.focus.pick(day)
        shell.toggleCalendar(navigation)
        #expect(navigation.isShowingCalendar)
        #expect(shell.clock.day(of: shell.view.anchor) == day)
        shell.view.step(by: 3)
        shell.toggleCalendar(navigation)
        #expect(!navigation.isShowingCalendar)
        #expect(shell.focus.day == day)
    }

    @Test("a new window opens on the day in front, and keeps its own")
    func newWindow() throws {
        let shell = CalendarShell(
            store: try MailStore.inMemory(), clock: try CalendarMirrorFixture.clock(at: "2027-01-14 10:40"))
        let picked = CivilDay(year: 2027, month: 1, day: 20)
        shell.focus.pick(picked)
        let first = shell.newWindow()
        #expect(first.day == picked && first.mode == nil)
        shell.view.show(.week)
        shell.commands.windowChanged(UUID(), isKey: true, isMain: true, calendar: shell.view)
        let second = shell.newWindow()
        #expect(second.day == shell.clock.today && second.mode == .week)
        #expect(second.id != shell.newWindow().id)
        #expect(try JSONDecoder().decode(CalendarWindowRequest.self, from: JSONEncoder().encode(second)) == second)
    }

    // MARK: A relaunch

    @Test("the panel, its width and the view survive a relaunch; the day does not")
    func relaunch() async throws {
        let store = try MailStore.inMemory()
        let clock = try CalendarMirrorFixture.clock(at: "2027-01-14 10:40")
        let shell = CalendarShell(store: store, clock: clock)
        #expect(!shell.isAgendaOpen)
        shell.setAgendaOpen(true)
        shell.resizeAgenda(to: 333)
        shell.saveAgendaWidth()
        shell.view.show(.week)
        shell.view.show(CivilDay(year: 2026, month: 1, day: 1))
        #expect(await stored(store, "agenda.isOpen", "1"))
        #expect(await stored(store, "agenda.width", "333.0"))
        #expect(await stored(store, "calendar.view", "week"))

        let next = CalendarShell(store: store, clock: clock)
        await next.load()
        #expect(next.isAgendaOpen && next.agendaWidth == 333)
        #expect(next.view.mode == .week && next.view.anchor == .today)
    }

    @Test("a window left in the calendar comes back in it, with its mailbox underneath")
    func calendarFlag() async throws {
        let store = try MailStore.inMemory()
        let navigation = NavigationState(store: store)
        var heard: [Int64?] = []
        navigation.mailboxDidChange = { heard.append($0) }
        navigation.select(.mailbox(42))
        navigation.setShowingCalendar(true)
        // Opening the calendar is not choosing something else.
        #expect(navigation.selection == .mailbox(42) && heard == [42])
        #expect(await stored(store, "navigation.calendar", "1"))

        let next = NavigationState(store: store)
        await next.restoreCalendar()
        await next.load()
        #expect(next.isShowingCalendar && next.selection == .mailbox(42))
        next.setShowingCalendar(false)
        #expect(await stored(store, "navigation.calendar", nil))
    }

    @Test("asking for a mailbox goes back to mail, also the one that is selected already")
    func selectingLeavesTheCalendar() throws {
        let navigation = NavigationState(store: try MailStore.inMemory())
        navigation.select(.mailbox(42))
        navigation.setShowingCalendar(true)
        navigation.select(.mailbox(42))
        #expect(!navigation.isShowingCalendar)
        navigation.setShowingCalendar(true)
        navigation.select(nil)
        #expect(navigation.isShowingCalendar)
    }

    private func stored(_ store: MailStore, _ key: String, _ value: String?) async -> Bool {
        for _ in 0..<2_000 {
            if (try? await store.metaValue(forKey: key)) == value { return true }
            await Task.yield()
        }
        return false
    }
}
