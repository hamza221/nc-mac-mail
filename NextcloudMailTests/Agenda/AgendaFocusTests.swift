// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing

@testable import NextcloudMail

/// Which day the panel is on, with three parties writing to it in no fixed order.
@Suite("Agenda focus")
@MainActor
struct AgendaFocusTests {
    private let today = CivilDay(year: 2027, month: 1, day: 14)
    private let meeting = CivilDay(year: 2027, month: 1, day: 20)
    private let picked = CivilDay(year: 2027, month: 2, day: 1)

    private func focus() throws -> AgendaFocus {
        AgendaFocus(clock: try CalendarMirrorFixture.clock(at: "2027-01-14 10:40"))
    }

    private func proposal() throws -> CalendarGridItem {
        try GridFixture().item("Menu tasting", "2027-01-20 10:00", "2027-01-20 11:00")
    }

    @Test("today, until the open message has a day of its own")
    func followsTheMessage() throws {
        let focus = try focus()
        #expect(focus.day == today)
        focus.messageOpened(1)
        focus.suggest(day: meeting, for: 1)
        #expect(focus.day == meeting)
        focus.messageOpened(2)
        #expect(focus.day == today)
    }

    @Test("a picked day stays until the next message, also when a suggestion comes late")
    func pickedDayStays() throws {
        let focus = try focus()
        focus.messageOpened(1)
        focus.pick(picked)
        focus.suggest(day: meeting, for: 1)
        #expect(focus.day == picked)
        // The list lost its selection, or the same message was reported again.
        focus.messageOpened(1)
        focus.messageOpened(nil)
        #expect(focus.day == picked)
        focus.messageOpened(2)
        #expect(focus.day == today)
    }

    @Test("an answer about a message that is no longer open is ignored")
    func lateAnswers() throws {
        let focus = try focus()
        focus.messageOpened(1)
        focus.messageOpened(2)
        focus.suggest(day: meeting, for: 1)
        focus.propose(try proposal(), for: 1)
        #expect(focus.day == today)
        #expect(focus.proposal == nil)
    }

    @Test("the invitation is drawn as proposed, and goes with its message")
    func proposed() throws {
        let focus = try focus()
        focus.messageOpened(1)
        focus.propose(try proposal(), for: 1)
        #expect(focus.proposal?.answer == .proposed)
        #expect(focus.proposal?.canMove == false)
        // Looking at another day does not answer it.
        focus.pick(picked)
        #expect(focus.proposal != nil)
        focus.propose(nil, for: 1)
        #expect(focus.proposal == nil)
        focus.propose(try proposal(), for: 1)
        focus.messageOpened(nil)
        #expect(focus.proposal == nil)
    }

    @Test("the time a day is shown for goes with that day")
    func time() throws {
        let focus = try focus()
        let time = DateInterval(start: meeting.start(in: .gmt), duration: 3_600)
        focus.messageOpened(1)
        focus.suggest(day: meeting, time: time, for: 1)
        #expect(focus.time == time)
        focus.step(by: 1)
        #expect(focus.time == nil)
        focus.pick(picked, time: time)
        #expect(focus.time == time)
        focus.messageOpened(2)
        #expect(focus.time == nil)
    }

    @Test("stepping starts from the day on screen, and Today goes back")
    func steps() throws {
        let focus = try focus()
        focus.messageOpened(1)
        focus.suggest(day: meeting, for: 1)
        focus.step(by: 1)
        #expect(focus.day == CivilDay(year: 2027, month: 1, day: 21))
        focus.step(by: -21)
        #expect(focus.day == CivilDay(year: 2026, month: 12, day: 31))
        focus.pickToday()
        #expect(focus.anchor == .today)
    }
}

/// Where the panel fits, with the window's columns as they are.
@Suite("Agenda placement")
struct AgendaPlacementTests {
    @Test(
        "beside the message as long as that keeps 420 points",
        arguments: [
            // Three columns at their first widths: 240 and 320 before the message.
            (1_260.0, 560.0, 280.0, AgendaPlacement.beside), (1_259, 560, 280, .over),
            // The 1,100 points this rule replaces: too narrow for these columns, and enough for two.
            (1_100, 560, 280, .over), (1_100, 240, 280, .beside),
            (940, 240, 280, .beside), (939, 240, 280, .over),
            // The sidebar is hidden.
            (1_020, 320, 280, .beside),
            // A panel and columns dragged wide.
            (1_440, 800, 280, .over), (1_440, 560, 400, .beside), (1_440, 640, 400, .over),
        ])
    func rule(window: Double, leading: Double, panel: Double, expected: AgendaPlacement) {
        #expect(AgendaPlacement(windowWidth: window, leading: leading, panelWidth: panel) == expected)
    }

    @Test("a drag stops at the ends")
    func widths() {
        #expect(AgendaPlacement.width(10) == 260)
        #expect(AgendaPlacement.width(300) == 300)
        #expect(AgendaPlacement.width(900) == 400)
    }
}
