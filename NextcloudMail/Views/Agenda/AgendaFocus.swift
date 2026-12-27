// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Observation

/// Which day the agenda panel shows, and the invitation it draws there.
///
/// The shell calls ``messageOpened(_:)`` when another message is opened. Whoever reads the message
/// (WS-56) then answers, as late as it likes, with ``suggest(day:for:)`` and
/// ``propose(_:for:)``. The rules are in one place because three parties write here and the order
/// they arrive in is not known:
///
/// - Today, unless the open message suggests a day.
/// - A day the user picked wins over the message, until another message is opened.
/// - A suggestion for a message that is no longer open is ignored.
/// - The proposed invitation is the open message's, whatever day the panel is on.
@MainActor
@Observable
final class AgendaFocus {
    /// The invitation of the open message that is in no calendar yet, drawn dashed.
    private(set) var proposal: CalendarGridItem?

    private var picked: DayAnchor?
    private var pickedTime: DateInterval?
    private var suggested: CivilDay?
    private var suggestedTime: DateInterval?
    private var messageId: Int64?
    private let clock: CalendarClock

    init(clock: CalendarClock) {
        self.clock = clock
    }

    /// The panel's day. Moves at midnight while it is on today.
    var anchor: DayAnchor { picked ?? suggested.map(DayAnchor.day) ?? .today }
    var day: CivilDay { clock.day(of: anchor) }
    var date: Date { clock.date(of: anchor) }
    /// What the day is shown for, to be scrolled to. Nil for a day somebody only turned to.
    var time: DateInterval? { picked == nil ? suggestedTime : pickedTime }

    /// Another message is open, or none. Without one the day the user picked stays: closing a
    /// message is not opening the next.
    func messageOpened(_ id: Int64?) {
        guard id != messageId else { return }
        messageId = id
        proposal = nil
        suggested = nil
        suggestedTime = nil
        if id != nil { setPicked(nil) }
    }

    /// The day the message is about: its invitation's, or a date found in its text. Nil when it
    /// has none.
    func suggest(day: CivilDay?, time: DateInterval? = nil, for message: Int64) {
        guard message == messageId else { return }
        suggested = day
        suggestedTime = time
    }

    /// The message's unanswered invitation, or nil once it is in a calendar.
    func propose(_ item: CalendarGridItem?, for message: Int64) {
        guard message == messageId else { return }
        proposal = item.map {
            var item = $0
            item.answer = .proposed
            item.canMove = false
            return item
        }
    }

    /// The user chose a day.
    func pick(_ day: CivilDay, time: DateInterval? = nil) { setPicked(.day(day), time: time) }

    /// The user asked for today, which goes on being today after midnight.
    func pickToday() { setPicked(.today) }

    func step(by days: Int) {
        let calendar = clock.calendar
        guard let new = calendar.date(byAdding: .day, value: days, to: date) else { return }
        pick(clock.day(of: new))
    }

    private func setPicked(_ anchor: DayAnchor?, time: DateInterval? = nil) {
        picked = anchor
        pickedTime = time
    }
}
