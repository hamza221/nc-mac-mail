// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import Testing

@testable import NextcloudMail

/// The gestures end to end: events into a hosted grid, intents out. What the pure tests cannot
/// see is whether SwiftUI delivers the drag at all, in which coordinates, and whether Escape
/// reaches the grid while the button is down.
@Suite("Calendar grid: hosted", .serialized)
@MainActor
struct CalendarGridHostedTests {
    /// A week of 700 points of days after the hour gutter, and exactly 24 hours of 40 points, so
    /// nothing scrolls and every point can be computed.
    private struct Week {
        let host: GridHost
        let grid: GridFixture
        let allDay = CalendarGridMetrics.laneHeight + 4
        let header: CGFloat = 40

        @MainActor
        init(_ items: (GridFixture) throws -> [CalendarGridItem], isRightToLeft: Bool = false) throws {
            grid = try GridFixture()
            let date = try grid.date("2027-01-14")
            host = GridHost(
                mode: .week, date: date, items: try items(grid),
                configuration: CalendarGridConfiguration(calendar: grid.calendar),
                now: try grid.date("2027-01-14 12:00"),
                size: CGSize(width: CalendarGridMetrics.hourGutter + 700, height: header + allDay + 960),
                isRightToLeft: isRightToLeft)
        }

        /// The middle of a column, Monday being 0.
        func point(_ day: Int, hour: CGFloat) -> CGPoint {
            CGPoint(
                x: CalendarGridMetrics.hourGutter + (CGFloat(day) + 0.5) * 100, y: header + allDay + hour * 40)
        }

        func allDayPoint(_ day: Int) -> CGPoint { CGPoint(x: point(day, hour: 0).x, y: header + 10) }
    }

    private func meeting(_ grid: GridFixture) throws -> [CalendarGridItem] {
        [try grid.item("meeting", "2027-01-14 10:00", "2027-01-14 12:00")]
    }

    @Test func draggingOverEmptySlotsCreates() throws {
        let week = try Week { _ in [] }
        defer { week.host.close() }
        week.host.drag(week.point(1, hour: 9.1), to: week.point(1, hour: 10.6))
        guard case .create(let range)? = week.host.model.intents.first else {
            Issue.record("no create intent: \(week.host.model.intents)")
            return
        }
        #expect(range == (try week.grid.range("2027-01-12 09:00", "2027-01-12 11:00")))
        #expect(week.host.model.intents.count == 1)
        #expect(week.host.model.selection == .range(range))
    }

    @Test func draggingAnEventMovesIt() throws {
        let week = try Week(meeting)
        defer { week.host.close() }
        week.host.drag(week.point(3, hour: 11), to: week.point(4, hour: 13))
        guard case .move(let id, let range)? = week.host.model.intents.first else {
            Issue.record("no move intent: \(week.host.model.intents)")
            return
        }
        #expect(id == "meeting")
        #expect(range == (try week.grid.range("2027-01-15 12:00", "2027-01-15 14:00")))
    }

    @Test func draggingIntoTheAllDayAreaMakesItAllDay() throws {
        let week = try Week(meeting)
        defer { week.host.close() }
        week.host.drag(week.point(3, hour: 11), to: week.allDayPoint(2))
        guard case .move(_, let range)? = week.host.model.intents.first else {
            Issue.record("no move intent: \(week.host.model.intents)")
            return
        }
        #expect(range == (try week.grid.range("2027-01-13", "2027-01-14", allDay: true)))
    }

    @Test func bothEndsResize() throws {
        let week = try Week(meeting)
        defer { week.host.close() }
        week.host.drag(week.point(3, hour: 11.95), to: week.point(3, hour: 13.95))
        week.host.drag(week.point(3, hour: 10.05), to: week.point(3, hour: 9.05))
        let ranges = week.host.model.intents.compactMap { intent -> CalendarGridRange? in
            if case .resize(_, let range) = intent { range } else { nil }
        }
        #expect(
            ranges == [
                try week.grid.range("2027-01-14 10:00", "2027-01-14 14:00"),
                try week.grid.range("2027-01-14 09:00", "2027-01-14 12:00"),
            ])
    }

    @Test func escapeCancelsADrag() throws {
        let week = try Week(meeting)
        defer { week.host.close() }
        week.host.press(week.point(3, hour: 11), dragTo: week.point(4, hour: 13))
        week.host.key(GridHost.Key.escape)
        week.host.mouse(.leftMouseDragged, week.point(5, hour: 14))
        week.host.mouse(.leftMouseUp, week.point(5, hour: 14))
        #expect(week.host.model.intents.isEmpty)
        // And the next drag works again.
        week.host.drag(week.point(3, hour: 11), to: week.point(3, hour: 12))
        #expect(week.host.model.intents.count == 1)
    }

    @Test func aDragBackToTheStartAsksForNothing() throws {
        let week = try Week(meeting)
        defer { week.host.close() }
        week.host.press(week.point(3, hour: 11), dragTo: week.point(5, hour: 15))
        week.host.mouse(.leftMouseDragged, week.point(3, hour: 11.05))
        week.host.mouse(.leftMouseUp, week.point(3, hour: 11.05))
        #expect(week.host.model.intents.isEmpty)
    }

    @Test func anEventThatCannotMoveStays() throws {
        let week = try Week { grid in
            var item = try grid.item("meeting", "2027-01-14 10:00", "2027-01-14 12:00")
            item.canMove = false
            return [item]
        }
        defer { week.host.close() }
        week.host.drag(week.point(3, hour: 11), to: week.point(4, hour: 13))
        #expect(!week.host.model.intents.contains { if case .open = $0 { false } else { true } })
    }

    @Test func clickSelectsAndDoubleClickOpens() throws {
        let week = try Week(meeting)
        defer { week.host.close() }
        week.host.click(week.point(3, hour: 11))
        #expect(week.host.model.selection == .item("meeting"))
        #expect(week.host.model.intents.isEmpty)
        week.host.click(week.point(3, hour: 11))
        guard case .open("meeting")? = week.host.model.intents.first else {
            Issue.record("no open intent: \(week.host.model.intents)")
            return
        }
    }

    /// Right to left, Monday is the rightmost column; gestures still report from the left.
    @Test func rightToLeftDragsLandOnTheDayUnderThePointer() throws {
        let week = try Week({ _ in [] }, isRightToLeft: true)
        defer { week.host.close() }
        func mirrored(_ point: CGPoint) -> CGPoint {
            CGPoint(x: CalendarGridMetrics.hourGutter + 700 - point.x, y: point.y)
        }
        week.host.drag(mirrored(week.point(1, hour: 9.1)), to: mirrored(week.point(1, hour: 9.8)))
        guard case .create(let range)? = week.host.model.intents.first else {
            Issue.record("no create intent: \(week.host.model.intents)")
            return
        }
        #expect(range == (try week.grid.range("2027-01-12 09:00", "2027-01-12 10:00")))
        // The left arrow is forward in time here.
        week.host.key(GridHost.Key.left)
        #expect(week.host.model.selection == .range(try week.grid.range("2027-01-13 09:30", "2027-01-13 10:00")))
    }

    @Test func theKeyboardSelectsCreatesAndOpens() throws {
        let week = try Week(meeting)
        defer { week.host.close() }
        week.host.click(week.point(0, hour: 9.1))
        week.host.key(GridHost.Key.right)
        week.host.key(GridHost.Key.down, .shift)
        let range = try week.grid.range("2027-01-12 09:00", "2027-01-12 10:00")
        #expect(week.host.model.selection == .range(range))
        week.host.key(GridHost.Key.enter)
        guard case .create(range)? = week.host.model.intents.last else {
            Issue.record("no create intent: \(week.host.model.intents)")
            return
        }
        week.host.key(GridHost.Key.tab)
        #expect(week.host.model.selection == .item("meeting"))
        week.host.key(GridHost.Key.enter)
        guard case .open("meeting")? = week.host.model.intents.last else {
            Issue.record("no open intent: \(week.host.model.intents)")
            return
        }
        week.host.key(GridHost.Key.escape)
        #expect(week.host.model.selection == nil)
    }

    @Test func leavingTheWeekAsksTheCallerToFollow() throws {
        let week = try Week { _ in [] }
        defer { week.host.close() }
        week.host.click(week.point(6, hour: 9.1))
        week.host.key(GridHost.Key.right)
        guard case .reveal(let day)? = week.host.model.intents.last else {
            Issue.record("no reveal intent: \(week.host.model.intents)")
            return
        }
        #expect(day == (try week.grid.date("2027-01-18")))
    }

    @Test func draggingInAMonthMovesByDaysAndCreatesWholeDays() throws {
        let grid = try GridFixture()
        // Five weeks of 100 points under the 28-point header, 100 points a day.
        let host = GridHost(
            mode: .month, date: try grid.date("2027-01-14"), items: try meeting(grid),
            configuration: CalendarGridConfiguration(calendar: grid.calendar),
            now: try grid.date("2027-01-14 12:00"), size: CGSize(width: 700, height: 528))
        defer { host.close() }
        // Thursday, 14 January: third row, fourth column, first line under the number.
        let event = CGPoint(x: 350, y: 28 + 200 + CalendarGridMetrics.dayNumberHeight + 8)
        host.drag(event, to: CGPoint(x: 450, y: event.y + 100))
        guard case .move(_, let moved)? = host.model.intents.first else {
            Issue.record("no move intent: \(host.model.intents)")
            return
        }
        #expect(moved == (try grid.range("2027-01-22 10:00", "2027-01-22 12:00")))
        host.drag(CGPoint(x: 50, y: 28 + 380), to: CGPoint(x: 250, y: 28 + 380))
        guard case .create(let created)? = host.model.intents.last else {
            Issue.record("no create intent: \(host.model.intents)")
            return
        }
        #expect(created == (try grid.range("2027-01-18", "2027-01-21", allDay: true)))
    }

    /// VoiceOver's view of a week: the day, then its events in time order.
    @Test func voiceOverReadsTheDayThenItsEventsInOrder() throws {
        let week = try Week { grid in
            [
                try grid.item("second", "2027-01-14 14:00", "2027-01-14 15:00"),
                try grid.item("first", "2027-01-14 10:00", "2027-01-14 12:00"),
            ]
        }
        defer { week.host.close() }
        let labels = Self.labels(week.host.view)
        let day = try #require(labels.lastIndex { $0 == "Thursday, 14 January 2027, Today, 2 events" }, "\(labels)")
        try #require(labels.count > day + 2)
        #expect(labels[day + 1] == "first, Thursday, 14 January 2027, 10:00 to 12:00")
        #expect(labels[day + 2] == "second, Thursday, 14 January 2027, 14:00 to 15:00")
    }

    /// In a month the bars of a week are laid over its days, so the order has to be asked for.
    @Test func voiceOverReadsAMonthDayByDay() throws {
        let grid = try GridFixture()
        let host = GridHost(
            mode: .month, date: try grid.date("2027-01-14"),
            items: [
                try grid.item("friday", "2027-01-15 09:00", "2027-01-15 10:00"),
                try grid.item("trip", "2027-01-14", "2027-01-16", allDay: true),
                try grid.item("late", "2027-01-14 14:00", "2027-01-14 15:00"),
                try grid.item("early", "2027-01-14 10:00", "2027-01-14 12:00"),
            ],
            configuration: CalendarGridConfiguration(calendar: grid.calendar),
            now: try grid.date("2027-01-14 12:00"), size: CGSize(width: 900, height: 900))
        defer { host.close() }
        let labels = Self.labels(host.view)
        let start = try #require(labels.firstIndex { $0.hasPrefix("Thursday, 14 January") }, "\(labels)")
        #expect(
            labels[start...].prefix(6).map { String($0.prefix { $0 != "," }) }
                == ["Thursday", "trip", "early", "late", "Friday", "friday"])
    }

    /// Every accessibility label under a view, in reading order.
    ///
    /// SwiftUI's elements answer the messages without adopting `NSAccessibilityProtocol`, and
    /// SwiftUI builds them only once something announces itself as an assistive technology would.
    private static func labels(_ view: NSView) -> [String] {
        NSApp.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        _ = collect(view)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        return collect(view)
    }

    private static func collect(_ element: AnyObject) -> [String] {
        let label = element.perform(#selector(NSView.accessibilityLabel))?.takeUnretainedValue() as? String
        let children = element.perform(#selector(NSView.accessibilityChildren))?.takeUnretainedValue() as? [AnyObject]
        return [label].compactMap(\.self).filter { !$0.isEmpty } + (children ?? []).flatMap(collect)
    }
}
