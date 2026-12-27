// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailStore
import SwiftUI
import Testing

@testable import NextcloudMail

/// The main window with the calendar in it, for real: only AppKit and SwiftUI together decide
/// whether mail is still where it was.
@Suite("Calendar in the main window", .serialized)
@MainActor
struct CalendarShellHostedTests {
    private func open(
        _ mirror: ShellMirror, width: CGFloat = 1_300, takesClicks: Bool = false
    ) async throws
        -> ShellHost
    {
        let host = try ShellHost(mirror, size: CGSize(width: width, height: 760), takesClicks: takesClicks)
        host.session.navigation.select(.mailbox(mirror.inboxId))
        #expect(await waitUntil { ((try? host.messageTable().numberOfRows) ?? 0) >= 60 })
        try host.messageTable().selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        // The sidebar, the list and the message.
        #expect(await waitUntil { host.views(NSScrollView.self).count >= 3 })
        try await host.settle(.milliseconds(600))
        return host
    }

    @Test("going to the calendar and back changes nothing in mail")
    func exactRestoration() async throws {
        let host = try await open(try await ShellMirror.seed())
        defer { host.close() }
        let list = try #require(try host.messageTable().enclosingScrollView)
        let scrollers = host.views(NSScrollView.self).filter { ($0.documentView?.frame.height ?? 0) > 800 }
        #expect(scrollers.contains(list))
        // The list and the message.
        #expect(scrollers.count >= 2)
        for (index, scroller) in scrollers.enumerated() {
            scroller.contentView.scroll(to: NSPoint(x: 0, y: 137 + index * 50))
            scroller.reflectScrolledClipView(scroller.contentView)
        }
        try await host.settle()
        host.window.makeFirstResponder(try host.messageTable())
        let before = scrollers.map(\.contentView.bounds)
        let selection = try host.messageTable().selectedRowIndexes
        #expect(!selection.isEmpty)

        let shell = host.session.calendar
        shell.toggleCalendar(host.session.navigation)
        try await host.settle(.milliseconds(600))
        #expect(host.session.navigation.isShowingCalendar)
        // Keys do not reach the list behind the calendar.
        #expect(host.window.firstResponder !== (try host.messageTable()))
        shell.view.show(.week)
        shell.view.step(by: 1)
        try await host.settle()
        #expect(scrollers.map(\.contentView.bounds) == before)

        shell.toggleCalendar(host.session.navigation)
        try await host.settle(.milliseconds(600))
        #expect(scrollers.allSatisfy { $0.window === host.window })
        #expect(scrollers.map(\.contentView.bounds) == before)
        #expect(try host.messageTable().selectedRowIndexes == selection)
        #expect(host.window.firstResponder === (try host.messageTable()))
        #expect(host.session.navigation.selection == .mailbox(host.mirror.inboxId))
    }

    @Test("clicks in the calendar are its own, arrows are the grid's, letters go on to the menu")
    func clicksAndKeys() async throws {
        let mirror = try await ShellMirror.seed()
        let host = try await open(mirror, takesClicks: true)
        defer { host.close() }
        let shell = host.session.calendar
        let selected = try host.messageTable().selectedRowIndexes
        #expect(!selected.isEmpty)
        shell.view.show(.week)
        shell.toggleCalendar(host.session.navigation)
        try await host.settle(.milliseconds(600))

        // Where the list is underneath, and where the message is.
        for x in [450.0, 1_000] {
            shell.view.selection = nil
            try await host.click(NSPoint(x: x, y: 60))
            try await host.settle()
            #expect(shell.view.selection != nil, "nothing at \(x)")
        }
        // The click gave the grid the keyboard.
        shell.view.selection = nil
        try host.key(125, "\u{F701}")
        try await host.settle()
        #expect(isRange(shell.view.selection))
        #expect(host.window.unhandledKeys.isEmpty)
        try host.key(38, "j")
        try host.key(51, "\u{7F}")
        #expect(host.window.unhandledKeys == ["j", "\u{7F}"])

        // Tab passes over the lists behind the calendar, or an arrow would open another message.
        for _ in 0..<8 {
            host.window.selectNextKeyView(nil)
            try await host.settle(.milliseconds(100))
            let focused = host.window.firstResponder as? NSView
            #expect(focused.map { sequence(first: $0, next: \.superview).allSatisfy { $0.alphaValue > 0 } } ?? true)
        }
        host.window.makeFirstResponder(try host.messageTable())
        try await host.settle(.milliseconds(100))
        try host.key(125, "\u{F701}")
        try await host.settle()
        #expect(try host.messageTable().selectedRowIndexes == selected)
    }

    @Test("a calendar's checkbox writes through the one hook, and says when that failed", arguments: [false, true])
    func checkbox(isRefusing: Bool) async throws {
        let mirror = try await CalendarMirrorFixture()
        try await mirror.calendar("Personal")
        let shell = CalendarShell(store: mirror.store, clock: mirror.clock)
        let login = try #require(mirror.logins.first)
        shell.catalog.watch([(login.sessionId, login.identity)])
        #expect(await waitUntil { shell.catalog.hasCalendars })
        let calendar = try #require(shell.catalog.logins.first?.calendars.first)
        var failures = 0
        // Nobody can write it: no control.
        #expect(shell.visibilityChange(of: calendar, sessionId: login.sessionId, failed: {}) == nil)

        let writer = RecordingVisibilityWriter(store: mirror.store, isRefusing: isRefusing)
        shell.visibility = writer
        let change = try #require(
            shell.visibilityChange(of: calendar, sessionId: login.sessionId) { failures += 1 })
        // The row alone: a click in a list waits for the real mouse to come up.
        let host = try ShellHost(
            try await ShellMirror.seed(calendars: false, messages: 1), size: CGSize(width: 240, height: 40),
            takesClicks: true
        ) { _ in AnyView(CalendarListRow(calendar: calendar, setShown: change) { Button("Edit…") {} }) }
        defer { host.close() }
        try await host.settle()
        // The window takes the size of the row.
        let bounds = try #require(host.window.contentView).bounds
        try await host.click(NSPoint(x: bounds.midX, y: bounds.midY))
        if isRefusing {
            #expect(await waitUntil { failures == 1 })
            #expect(shell.catalog.logins.first?.calendars.first?.isShown == true)
        } else {
            #expect(await waitUntil { shell.catalog.logins.first?.calendars.first?.isShown == false })
        }
        let written = await writer.written
        #expect(written.map(\.isShown) == [false] && written.map(\.sessionId) == [login.sessionId])
    }

    private func isRange(_ selection: CalendarGridSelection?) -> Bool {
        if case .range = selection { true } else { false }
    }

    @Test("the toolbar is the calendar's while it shows, and mail's again after")
    func toolbar() async throws {
        let host = try await open(try await ShellMirror.seed())
        defer { host.close() }
        let mail = host.visibleToolbarItems
        #expect(mail.contains("calendar.button") && mail.contains("agenda.toggle"))
        #expect(mail.contains { $0.contains("search") })
        let title = host.window.title
        func buttonFrame() throws -> CGRect {
            let item = try #require(
                host.window.toolbar?.items.first { $0.itemIdentifier.rawValue == "calendar.button" })
            let view = try #require(item.view)
            return view.convert(view.bounds, to: nil)
        }
        let place = try buttonFrame()

        host.session.navigation.setShowingCalendar(true)
        try await host.settle(.milliseconds(600))
        let own = host.visibleToolbarItems.filter { !$0.hasPrefix("NSToolbar") && !$0.hasPrefix("com.apple.") }
        #expect(
            own == [
                "calendar.button", "calendar.view", "calendar.previous", "calendar.today", "calendar.next",
                "calendar.legend", "calendar.search",
            ])
        #expect(!host.visibleToolbarItems.contains { $0.contains("searchField") })
        #expect(host.window.title == host.session.calendar.view.title(locale: Locale(identifier: "en_GB")))
        #expect(try buttonFrame() == place)

        host.session.navigation.setShowingCalendar(false)
        try await host.settle(.milliseconds(600))
        #expect(host.visibleToolbarItems.count == mail.count)
        #expect(host.window.title == title)
    }

    @Test("without a calendar the window has nothing new in it")
    func noCalendars() async throws {
        let host = try await open(try await ShellMirror.seed(calendars: false))
        defer { host.close() }
        // Left open in a time when there were calendars.
        host.session.calendar.setAgendaOpen(true)
        try await host.settle()
        #expect(!host.visibleToolbarItems.contains { $0.hasPrefix("calendar.") || $0.hasPrefix("agenda.") })
        let widths = host.views(NSScrollView.self).map(\.frame.maxX)
        #expect((widths.max() ?? 0) > 0)
        #expect(!host.session.calendar.catalog.hasCalendars)
    }

    @Test("the panel makes room where the message keeps its width, and lies over it where not")
    func placement() async throws {
        let mirror = try await ShellMirror.seed()
        for (width, isBeside) in [(1_440.0, true), (1_000.0, false)] {
            let host = try await open(mirror, width: width)
            defer { host.close() }
            let split = try #require(host.views(NSSplitView.self).max { $0.frame.width < $1.frame.width })
            #expect(abs(split.frame.width - width) < 1)
            host.session.calendar.setAgendaOpen(true)
            try await host.settle(.milliseconds(700))
            let expected = isBeside ? width - AgendaPlacement.defaultWidth : width
            #expect(abs(split.frame.width - expected) < 1, "\(width)")
        }
    }

    enum Opening: CaseIterable { case afterTheCalendar, remembered, outbox }

    /// An empty state is as wide as its text, and the outbox has no detail at all. The column is
    /// neither.
    @Test("with no message in the message column, its place is still the column's", arguments: Opening.allCases)
    func placementWithoutAMessage(opening: Opening) async throws {
        for (width, isBeside) in [(1_440.0, true), (1_000.0, false)] {
            let host = try ShellHost(try await ShellMirror.seed(), size: CGSize(width: width, height: 760))
            defer { host.close() }
            let shell = host.session.calendar
            if opening == .outbox { host.session.navigation.select(.outbox) }
            if opening == .remembered { shell.setAgendaOpen(true) }
            #expect(await waitUntil { shell.catalog.hasCalendars })
            try await host.settle(.milliseconds(600))
            if opening != .remembered {
                shell.toggleCalendar(host.session.navigation)
                try await host.settle(.milliseconds(600))
                shell.toggleCalendar(host.session.navigation)
                try await host.settle(.milliseconds(600))
                shell.setAgendaOpen(true)
            }
            try await host.settle(.milliseconds(700))
            let split = try #require(host.views(NSSplitView.self).max { $0.frame.width < $1.frame.width })
            let expected = isBeside ? width - AgendaPlacement.defaultWidth : width
            #expect(abs(split.frame.width - expected) < 1, "\(opening) at \(width): \(split.frame.width)")
        }
    }

    @Test("the calendar comes up over mail at launch, and a notification's mailbox brings mail back")
    func launchInTheCalendar() async throws {
        let mirror = try await ShellMirror.seed()
        try await mirror.store.setMetaValue("1", forKey: "navigation.calendar")
        let host = try ShellHost(mirror)
        defer { host.close() }
        await host.session.navigation.restoreCalendar()
        try await host.settle(.milliseconds(600))
        #expect(host.visibleToolbarItems.contains("calendar.view"))
        host.session.navigation.select(.mailbox(mirror.inboxId))
        try await host.settle(.milliseconds(600))
        #expect(!host.visibleToolbarItems.contains("calendar.view"))
        #expect(await waitUntil { ((try? host.messageTable().numberOfRows) ?? 0) >= 60 })
    }

    @Test("an event's summary points at the event, on both sides", arguments: [false, true])
    func summary(isRightToLeft: Bool) async throws {
        var look = ShellHost.Look()
        look.isRightToLeft = isRightToLeft
        let host = try ShellHost(try await ShellMirror.seed(), look: look)
        defer { host.close() }
        let shell = host.session.calendar
        shell.view.show(.week)
        host.session.navigation.setShowingCalendar(true)
        #expect(await waitUntil { shell.catalog.hasCalendars })
        try await host.settle(.milliseconds(600))
        let popovers = { (host.window.childWindows ?? []).count }
        #expect(popovers() == 0)

        let source = shell.makeSource()
        let dates = CalendarGridDates(CalendarGridConfiguration(calendar: shell.clock.calendar))
        source.show(
            CalendarEventsQuery(
                interval: dates.interval(for: .week, containing: shell.view.date), timeZone: shell.clock.timeZone,
                logins: shell.catalog.logins))
        #expect(await waitUntil { !source.snapshot.items.isEmpty })
        shell.view.selection = .item(try source.snapshot.item("Supplier meeting").id)
        #expect(await waitUntil { popovers() == 1 })
        try await host.settle()

        let anchor = try #require(host.views(EventPopoverAnchor.self).max { $0.frame.width < $1.frame.width })
        let frame = anchor.convert(anchor.bounds, to: nil)
        // Today's column, counted from the side the week starts on.
        let sidebar = try #require(host.views(NSSplitView.self).first?.arrangedSubviews.first).frame.width
        let day = (host.window.frame.width - sidebar - CalendarGridMetrics.hourGutter) / 7
        let index = try #require(
            dates.week(containing: shell.view.date).firstIndex { $0.contains(shell.view.date) })
        let leading = sidebar + CalendarGridMetrics.hourGutter + CGFloat(index) * day
        let expected = isRightToLeft ? host.window.frame.width - leading - frame.width : leading
        #expect(abs(frame.minX - expected) < 12, "\(frame) instead of \(expected)")

        shell.view.selection = nil
        #expect(await waitUntil { popovers() == 0 })
    }
}
