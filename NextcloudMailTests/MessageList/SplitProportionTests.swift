// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Testing

@testable import NextcloudMail

@Suite("The divider between the list and the message")
struct SplitProportionTests {
    private let split = SplitProportion(available: 400, minimumPaneHeight: 160)

    private func isClose(_ value: Double, _ expected: Double) -> Bool { abs(value - expected) < 0.000_1 }

    @Test("a saved fraction below the minimum is shown, and spoken, as the height drawn")
    func shownIsTheDrawnHeight() {
        #expect(split.topHeight(for: 0.25) == 160)
        #expect(isClose(split.shown(0.25), 0.4))
        #expect(isClose(split.shown(0.9), 0.6))
        #expect(isClose(split.shown(0.5), 0.5))
    }

    @Test("the first step moves the divider from where it is, not from the saved fraction")
    func firstStepMoves() {
        #expect(isClose(split.stepped(0.25, by: 1), 0.45))
        #expect(isClose(split.stepped(0.9, by: -1), 0.55))
    }

    @Test("steps stop at both minimums")
    func stepsStop() {
        #expect(isClose(split.stepped(0.4, by: -1), 0.4))
        #expect(isClose(split.stepped(0.58, by: 1), 0.6))
    }

    @Test("a drag starts from the drawn divider too")
    func dragStartsFromTheDrawnDivider() {
        #expect(isClose(split.moved(0.25, by: 20), 0.45))
    }

    @Test("a window too short for both panes splits evenly and leaves the saved fraction alone")
    func tooShort() {
        let short = SplitProportion(available: 300, minimumPaneHeight: 160)
        #expect(short.topHeight(for: 0.7) == 150)
        #expect(short.shown(0.7) == 0.5)
        #expect(short.stepped(0.7, by: 1) == 0.7)
        let empty = SplitProportion(available: 0, minimumPaneHeight: 160)
        #expect(empty.shown(0.7) == 0.5)
        #expect(empty.moved(0.7, by: 10) == 0.7)
    }
}
