// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI
import Testing

@testable import NextcloudMail

/// The browser in a window that is on no display: events in, rows of the mirror out.
@MainActor
final class BrowserHost {
    let fixture: CalendarEditingFixture
    let host: ShellHost
    private(set) var opened: [URL] = []

    var shell: CalendarShell { fixture.shell }
    private var bounds: CGRect { host.window.contentView?.bounds ?? .zero }

    /// A week of 24 hours of 40 points with one line of all-day events, so that nothing scrolls.
    private static let header: CGFloat = 40
    private static let allDay = CalendarGridMetrics.laneHeight + 4
    static let size = CGSize(width: CalendarGridMetrics.hourGutter + 700, height: header + allDay + 960)

    init(
        _ fixture: CalendarEditingFixture, mode: CalendarGridMode = .week, size: CGSize = BrowserHost.size,
        look: ShellHost.Look = .init(), takesClicks: Bool = true
    ) async throws {
        self.fixture = fixture
        fixture.shell.view.show(mode)
        let box = Box()
        let now = fixture.shell.clock.now
        host = try ShellHost(
            try await ShellMirror.seed(calendars: false, messages: 1), size: size, look: look, takesClicks: takesClicks
        ) { _ in
            AnyView(
                CalendarBrowser(shell: fixture.shell, view: fixture.shell.view, now: now)
                    .frame(width: size.width, height: size.height)
                    .environment(\.openURL, OpenURLAction { box.open($0) }))
        }
        box.host = self
        try await host.settle(.milliseconds(600))
    }

    @MainActor
    private final class Box {
        weak var host: BrowserHost?
        func open(_ url: URL) -> OpenURLAction.Result {
            host?.opened.append(url)
            return .handled
        }
    }

    /// The middle of a column, Monday being 0, from the bottom left as AppKit counts.
    func point(_ day: Int, hour: CGFloat) -> NSPoint {
        NSPoint(
            x: CalendarGridMetrics.hourGutter + (CGFloat(day) + 0.5) * 100,
            y: bounds.height - (Self.header + Self.allDay + hour * 40))
    }

    func mouse(_ type: NSEvent.EventType, _ point: NSPoint) async throws {
        let event = try #require(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: host.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1))
        host.window.sendEvent(event)
        try await host.settle(.milliseconds(20))
    }

    func drag(_ from: NSPoint, to: NSPoint) async throws {
        try await mouse(.leftMouseDown, from)
        for step in 1...4 {
            let part = CGFloat(step) / 4
            try await mouse(
                .leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part))
        }
        try await mouse(.leftMouseUp, to)
    }

    /// Clicks one of the buttons under each other in the question about a series.
    ///
    /// - Parameter fromBottom: Cancel is 0. By place, because SwiftUI's buttons are no controls of
    ///   AppKit's, and it makes them for VoiceOver only while somebody listens.
    func answer(fromBottom index: Int) async throws {
        let window = host.window
        #expect(await waitUntil { window.attachedSheet != nil }, "no question")
        let sheet = try #require(window.attachedSheet)
        try await host.settle()
        let metrics = NCTheme.nextcloud.metrics.spacing
        let pitch = Self.buttonHeight + metrics.standard
        let point = NSPoint(
            x: sheet.frame.width / 2, y: metrics.loose + Self.buttonHeight / 2 + CGFloat(index) * pitch)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            sheet.sendEvent(
                try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)))
            try await host.settle(.milliseconds(50))
        }
    }

    private static let buttonHeight: CGFloat = 24
}

@Suite("Calendar browser: hosted", .serialized)
@MainActor
struct CalendarBrowserHostedTests {
    private static let hour = [
        "DTSTART;TZID=Europe/Berlin:20270114T100000", "DTEND;TZID=Europe/Berlin:20270114T120000",
    ]

    @Test("a drag moves an event in the mirror, an end resizes it, and the line takes it back")
    func dragAndResize() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add("a", Self.hour + ["SUMMARY:Dentist"], to: fixture.calendar)
        let browser = try await BrowserHost(fixture)
        defer { browser.host.close() }
        // On a busy machine the first drag can come before the grid has the event. It then only selects
        // empty time.
        var isMoved = false
        for _ in 0..<4 where !isMoved {
            try await browser.drag(browser.point(3, hour: 11), to: browser.point(4, hour: 13))
            isMoved = await eventually(
                { try await fixture.starts("Dentist") == ["2027-01-15 12:00"] }, limit: .seconds(3))
        }
        #expect(isMoved)
        #expect(browser.host.window.attachedSheet == nil)
        // The selection a drag leaves opens no summary.
        #expect(browser.host.window.childWindows?.isEmpty ?? true)

        try await browser.host.settle()
        try await browser.drag(browser.point(4, hour: 13.95), to: browser.point(4, hour: 15.95))
        #expect(
            await eventually {
                try await fixture.stored("a").lines("DTEND") == ["DTEND;TZID=Europe/Berlin:20270115T160000"]
            })
        try await browser.host.settle()
        try await browser.drag(browser.point(4, hour: 12.05), to: browser.point(4, hour: 11.05))
        #expect(await eventually { try await fixture.starts("Dentist") == ["2027-01-15 11:00"] })
        fixture.shell.history.undo()
        #expect(await eventually { try await fixture.starts("Dentist") == ["2027-01-15 12:00"] })
    }

    @Test("a series asks in the window, and the button pressed is the change made")
    func question() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add(
            "a",
            ["DTSTART;TZID=Europe/Berlin:20270112T100000", "DTEND;TZID=Europe/Berlin:20270112T120000"]
                + ["SUMMARY:Stand-up", "RRULE:FREQ=DAILY;COUNT=4"], to: fixture.calendar)
        let browser = try await BrowserHost(fixture)
        defer { browser.host.close() }
        try await browser.drag(browser.point(2, hour: 11), to: browser.point(2, hour: 14))
        try await browser.answer(fromBottom: 0)
        try await browser.host.settle()
        #expect(try await fixture.rows().isEmpty)
        #expect(browser.host.window.attachedSheet == nil)

        try await browser.drag(browser.point(2, hour: 11), to: browser.point(2, hour: 14))
        try await browser.answer(fromBottom: 2)
        #expect(
            await eventually {
                try await fixture.starts("Stand-up") == [
                    "2027-01-12 10:00", "2027-01-13 13:00", "2027-01-14 13:00", "2027-01-15 13:00",
                ]
            })
        #expect(try await fixture.rows().map(\.kind) == [OperationKind.calendarSplit.rawValue])
    }

    @Test("a drag over empty time opens the editor on it, and Return on an event edits that")
    func editor() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add("a", Self.hour + ["SUMMARY:Dentist"], to: fixture.calendar)
        let editor = CalendarTasksTests.RecordingEditor()
        let browser = try await BrowserHost(fixture)
        defer { browser.host.close() }
        // Without an editor nothing opens.
        try await browser.drag(browser.point(1, hour: 9.1), to: browser.point(1, hour: 10.6))
        #expect(editor.requests.isEmpty)
        fixture.shell.editor = editor
        try await browser.host.settle()
        try await browser.drag(browser.point(1, hour: 9.1), to: browser.point(1, hour: 10.6))
        #expect(
            editor.requests == [
                .new(EventSeed(at: try fixture.grid.range("2027-01-12 09:00", "2027-01-12 11:00")))
            ])
        let (entry, item) = try await fixture.event("Dentist")
        try browser.host.key(48, "\t")
        try await browser.host.settle()
        #expect(fixture.shell.view.selection == .item(item.id))
        try browser.host.key(36, "\r")
        try await browser.host.settle()
        #expect(
            editor.requests.last
                == .existing(objectId: entry.event.objectId, recurrenceID: entry.event.recurrenceID))
    }

    @Test("the grid has the keyboard as soon as it is there")
    func focus() async throws {
        let fixture = try await CalendarEditingFixture()
        let browser = try await BrowserHost(fixture)
        defer { browser.host.close() }
        #expect(fixture.shell.view.selection == nil)
        try browser.host.key(125, "\u{F701}")
        try await browser.host.settle()
        guard case .range? = fixture.shell.view.selection else {
            Issue.record("the arrow went nowhere: \(browser.host.window.unhandledKeys)")
            return
        }
    }

    @Test("over mail as well, where the list had the keyboard")
    func focusOverMail() async throws {
        let mirror = try await ShellMirror.seed()
        let host = try ShellHost(mirror, takesClicks: true)
        defer { host.close() }
        host.session.navigation.select(.mailbox(mirror.inboxId))
        #expect(await waitUntil { ((try? host.messageTable().numberOfRows) ?? 0) >= 60 })
        host.window.makeFirstResponder(try host.messageTable())
        let shell = host.session.calendar
        #expect(await waitUntil { shell.catalog.hasCalendars })
        shell.toggleCalendar(host.session.navigation)
        try await host.settle(.milliseconds(700))
        try host.key(125, "\u{F701}")
        try await host.settle()
        #expect(shell.view.selection != nil)
    }

    @Test("one click opens a task's page, once, and a second click opens it again")
    func taskPage() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add(
            "a", ["SUMMARY:Wine", "DTSTART:20270114T090000Z", "DUE:20270114T110000Z"], to: fixture.calendar,
            component: "VTODO")
        let browser = try await BrowserHost(fixture)
        defer { browser.host.close() }
        let popovers = { (browser.host.window.childWindows ?? []).count }
        // No Tasks app: what is known about it.
        try await browser.host.click(browser.point(3, hour: 11))
        #expect(await waitUntil { popovers() == 1 })
        fixture.shell.view.selection = nil
        #expect(await waitUntil { popovers() == 0 })

        try await fixture.mirror.store.save(
            serverSnapshot: ServerSnapshotRecord(
                loginId: fixture.login, serverVersion: "36.0.0", apps: ["tasks"], checkedAt: 0))
        let (features, login) = (fixture.shell.features, fixture.login)
        #expect(await waitUntil { features.has(.openInTasks, loginId: login) })
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
        // A double-click, which is one click too many.
        try await browser.host.click(browser.point(3, hour: 11))
        try await browser.host.click(browser.point(3, hour: 11))
        try await browser.host.settle()
        #expect(browser.opened.count == 1)
        #expect(popovers() == 0)
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
        try await browser.host.click(browser.point(3, hour: 11))
        #expect(await waitUntil { browser.opened.count == 2 })
    }

    @Test("search narrows the grid and lists the rest; the panels take turns")
    func panels() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add("a", Self.hour + ["SUMMARY:Dentist"], to: fixture.calendar)
        try await fixture.mirror.add("t", ["SUMMARY:Wine"], to: fixture.calendar, component: "VTODO")
        let browser = try await BrowserHost(fixture)
        defer { browser.host.close() }
        let grid = { browser.host.views(NSScrollView.self).map(\.frame.width).max() ?? 0 }
        let wide = grid()
        let tasks = fixture.shell.tasks
        #expect(await waitUntil { !tasks.tasks.isEmpty })
        fixture.shell.view.isShowingTasks = true
        try await browser.host.settle()
        #expect(grid() < wide)
        fixture.shell.view.isShowingTasks = false
        try await browser.host.settle()
        #expect(grid() == wide)
        fixture.shell.view.searchText = "dent"
        try await browser.host.settle()
        #expect(grid() < wide)
    }

    @Test("an event in conflict says so, and its summary leads to the choice")
    func conflict() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add("a", Self.hour + ["SUMMARY:Tasting"], to: fixture.calendar)
        let browser = try await BrowserHost(fixture)
        defer { browser.host.close() }
        try await browser.drag(browser.point(3, hour: 11), to: browser.point(4, hour: 11))
        #expect(await eventually { try await fixture.rows().count == 1 })
        try await CalendarConflictsTests.park(
            fixture.mirror.store, login: fixture.login, reason: .time,
            server: CalendarConflictsTests.object([
                "DTSTART:20270112T080000Z", "DTEND:20270112T100000Z", "SUMMARY:Tasting",
            ]))
        let conflicts = fixture.shell.conflicts
        #expect(await waitUntil { conflicts.items.count == 1 })
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
        fixture.shell.view.selection = nil
        try await browser.host.settle()
        try await browser.host.click(browser.point(4, hour: 11))
        #expect(await waitUntil { (browser.host.window.childWindows ?? []).count == 1 })

        try await conflicts.resolve(try #require(conflicts.items.first), keeping: .theirs)
        #expect(await eventually { try await fixture.starts("Tasting") == ["2027-01-12 09:00"] })
        #expect(await waitUntil { conflicts.items.isEmpty })
    }

    @Test("the display options reach the grid: a week number is there, and leads to its week")
    func weekNumbers() async throws {
        let fixture = try await CalendarEditingFixture()
        fixture.shell.display.showsWeekNumbers = true
        let browser = try await BrowserHost(fixture, mode: .month)
        defer { browser.host.close() }
        // At the top of the third of five rows: the week of the 11th.
        let header: CGFloat = 28
        let row = (BrowserHost.size.height - header) / 5
        try await browser.host.click(
            NSPoint(
                x: CalendarGridMetrics.weekNumberGutter / 2,
                y: BrowserHost.size.height - header - 2 * row - CalendarGridMetrics.dayNumberHeight / 2))
        try await browser.host.settle()
        #expect(fixture.shell.view.mode == .week)
        #expect(fixture.shell.clock.day(of: fixture.shell.view.anchor) == CivilDay(year: 2027, month: 1, day: 11))
    }
}
