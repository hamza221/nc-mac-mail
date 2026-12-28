// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailStore
import NextcloudUI
import Testing

@testable import NextcloudMail

/// One key, one meaning: what the window in front shows decides.
@Suite("Menu routing")
@MainActor
struct MenuRouterTests {
    private let window = UUID()
    private let listWindow = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
    private let center = NotificationCenter()

    private func router(selecting: Bool = true) async throws -> (MenuRouter, TriageMirror) {
        let mirror = try await TriageMirror.seed()
        let account = try #require(mirror.accounts.first)
        try await mirror.addMessages(count: 2, account: account)
        let context = TriageContext(store: mirror.store, keyWindow: KeyWindow(center: center))
        context.listWindow = listWindow
        center.post(name: NSWindow.didBecomeKeyNotification, object: listWindow)
        let list = MessageListStore(store: mirror.store)
        context.listStore = list
        context.navigation = NavigationState(store: mirror.store)
        context.navigation?.select(.mailbox(account.inboxId))
        context.openComposer = { _ in }
        list.show(.mailbox(account.inboxId), view: .flat)
        #expect(await waitUntil { list.rows.count == 2 })
        if selecting { list.selection = [list.rows[0].id] }
        await context.refreshAvailability()
        let shell = CalendarShell(
            store: mirror.store, clock: try CalendarMirrorFixture.clock(at: "2027-01-14 10:40"))
        shell.commands.windowChanged(window, isKey: true, isMain: true, calendar: nil)
        return (MenuRouter(context: context, shell: shell), mirror)
    }

    private func showCalendar(_ router: MenuRouter) {
        router.context.navigation?.setShowingCalendar(true)
        router.shell.commands.windowChanged(window, isKey: true, isMain: true, calendar: router.shell.view)
    }

    @Test("no key has two meanings in one place")
    func keysAreUnique() {
        for commands in [
            CalendarCommand.allCases.compactMap(\.shortcut),
            TriageAction.allCases.compactMap(\.shortcut),
        ] {
            // What works in both places, whatever the third menu is.
            let everywhere = ComposerCommand.allCases.map(\.defaultShortcut) + [CalendarCommand.toggleShortcut]
            let all = commands + everywhere
            #expect(Set(all).count == all.count)
        }
    }

    @Test("the keys of an open event are nobody else's, except Send, which a composer has")
    func eventKeys() {
        let others =
            CalendarCommand.allCases.compactMap(\.shortcut) + TriageAction.allCases.compactMap(\.shortcut)
            + ComposerCommand.allCases.filter { $0 != .sendNow }.map(\.defaultShortcut) + [
                CalendarCommand.toggleShortcut
            ]
        #expect(Set(others).isDisjoint(with: EventCommand.allCases.map(\.shortcut)))
    }

    @Test("an item is asked for its key, and the key belongs to what is on screen")
    func resolve() {
        typealias Router = MenuRouter
        #expect(Router.resolve(.mail(.junk), showingCalendar: false) == .mail(.junk))
        // The menu was built before the calendar opened.
        #expect(Router.resolve(.mail(.junk), showingCalendar: true) == .calendar(.next))
        #expect(Router.resolve(.mail(.compose), showingCalendar: true) == .calendar(.newEvent))
        #expect(Router.resolve(.calendar(.next), showingCalendar: false) == .mail(.junk))
        // Keys only one side has.
        #expect(Router.resolve(.mail(.archive), showingCalendar: true) == nil)
        #expect(Router.resolve(.mail(.delete), showingCalendar: true) == nil)
        #expect(Router.resolve(.calendar(.week), showingCalendar: false) == nil)
        #expect(Router.resolve(.calendar(.yearList), showingCalendar: false) == nil)
        // No key at all: not the first other action without one.
        #expect(Router.resolve(.mail(.move), showingCalendar: true) == nil)
    }

    @Test("in mail the calendar's commands are off, and in the calendar mail's are")
    func enabled() async throws {
        let (router, _) = try await router()
        #expect(router.isEnabled(.mail(.archive)))
        #expect(CalendarCommand.allCases.allSatisfy { !router.isEnabled(.calendar($0)) })

        showCalendar(router)
        #expect(TriageAction.allCases.allSatisfy { !router.isEnabled(.mail($0)) })
        #expect(router.isEnabled(.calendar(.next)))
        // Until there is an editor.
        #expect(!router.isEnabled(.calendar(.newEvent)))
        router.shell.view.newEvent = {}
        #expect(router.isEnabled(.calendar(.newEvent)))
    }

    @Test("an old Junk item in the calendar turns the page and leaves the message alone")
    func staleItem() async throws {
        let (router, mirror) = try await router()
        let selected = try #require(router.context.listStore?.selection.first)
        let mailbox = try await mirror.message(selected)?.mailboxId
        showCalendar(router)
        router.perform(.mail(.junk))
        router.perform(.mail(.delete))
        for _ in 0..<200 { await Task.yield() }
        #expect(router.shell.clock.day(of: router.shell.view.anchor) == CivilDay(year: 2027, month: 2, day: 14))
        #expect(try await mirror.message(selected)?.mailboxId == mailbox)
    }

    @Test("behind the calendar mail stays out of reach when another window is key")
    func otherKeyWindow() async throws {
        let (router, _) = try await router()
        showCalendar(router)
        router.shell.commands.windowChanged(window, isKey: false, isMain: true, calendar: router.shell.view)
        #expect(router.calendar == nil)
        #expect(!router.isEnabled(.mail(.archive)))
        #expect(!router.isEnabled(.calendar(.next)))
        center.post(name: NSWindow.didResignKeyNotification, object: listWindow)
        router.context.navigation?.setShowingCalendar(false)
        #expect(!router.isEnabled(.mail(.archive)))
        center.post(name: NSWindow.didBecomeKeyNotification, object: listWindow)
        #expect(router.isEnabled(.mail(.archive)))
    }

    @Test("the commands go to the calendar window in front, in whatever order the windows say so")
    func windowOrder() async throws {
        let (router, _) = try await router()
        let commands = router.shell.commands
        let other = CalendarViewState(clock: router.shell.clock, mode: .week)
        let second = UUID()
        // AppKit may report the new key window first.
        commands.windowChanged(second, isKey: true, isMain: false, calendar: other)
        commands.windowChanged(window, isKey: false, isMain: true, calendar: nil)
        #expect(commands.calendar === other)
        #expect(!commands.isMainWindowKey)
        router.perform(.calendar(.next))
        #expect(router.shell.clock.day(of: other.anchor) == CivilDay(year: 2027, month: 1, day: 21))
        #expect(router.shell.view.anchor == .today)
        commands.windowChanged(second, isKey: false, isMain: false, calendar: nil)
        commands.windowChanged(window, isKey: true, isMain: true, calendar: nil)
        #expect(commands.calendar == nil && commands.isMainWindowKey)
    }

    @Test("every command does what its title says")
    func commands() throws {
        let clock = try CalendarMirrorFixture.clock(at: "2027-01-14 10:40")
        let view = CalendarViewState(clock: clock)
        for command in CalendarCommand.allCases {
            guard let mode = command.mode else { continue }
            command.perform(in: view)
            #expect(view.mode == mode)
        }
        CalendarCommand.week.perform(in: view)
        #expect(CalendarCommand.next.title(in: view.mode) == "Next Week")
        CalendarCommand.previous.perform(in: view)
        #expect(clock.day(of: view.anchor) == CivilDay(year: 2027, month: 1, day: 7))
        CalendarCommand.today.perform(in: view)
        #expect(view.anchor == .today)
    }

    /// The menu bar of the app this test runs in.
    @Test("the menu bar has the calendar's items, and no key twice")
    func menuBar() throws {
        let menu = try #require(NSApp.mainMenu)
        for item in menu.items { item.submenu.map { $0.delegate?.menuNeedsUpdate?($0) } }
        let items = menu.items.flatMap { $0.submenu?.items ?? [] }
        let toggle = try #require(items.first { $0.title == "Calendar" && $0.keyEquivalent == "c" })
        #expect(toggle.keyEquivalentModifierMask == [.command, .option])
        #expect(items.contains { $0.title == "Show Agenda" })
        #expect(items.contains { $0.title == "New Calendar Window" })
        let letters = items.filter { !$0.keyEquivalent.isEmpty && $0.keyEquivalentModifierMask.isEmpty }
            .map(\.keyEquivalent)
        #expect(letters.contains("j"))
        #expect(Set(letters).count == letters.count)
    }
}
