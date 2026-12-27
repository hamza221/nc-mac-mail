// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailStore
import NCMailSync
import SwiftUI
import Testing

@testable import NextcloudMail

/// The page beside a calendar, in a window that is on no display: clicks in, another calendar and rows
/// of the mirror out.
@Suite("Calendar settings: hosted", .serialized)
@MainActor
struct CalendarSettingsHostedTests {
    private static let page = CGSize(width: 780, height: 1_900)
    private static let calendar = CGSize(width: 700, height: 700)

    /// - Parameter version: the server's. Nil: never checked.
    static func host(
        version: String? = "36.0.0", apps: [String] = ["calendar"], calendars: Bool = true,
        look: ShellHost.Look = .init(),
        size: CGSize = page, beside mode: CalendarGridMode? = nil
    ) async throws -> ShellHost {
        let mirror = try await ShellMirror.seed(calendars: calendars, messages: 1)
        let loginId = try #require(try await mirror.store.logins().first?.id)
        if let version {
            try await mirror.store.save(
                serverSnapshot: ServerSnapshotRecord(
                    loginId: loginId, serverVersion: version, apps: apps,
                    checkedAt: Int64(Date.now.timeIntervalSince1970) - 180))
        }
        if calendars, let row = try await mirror.store.calendars(loginId: loginId).first(where: \.canBeDefault) {
            var row = row
            row.isDefaultSchedule = true
            try await mirror.store.upsert(calendar: row)
        }
        let full = CGSize(width: size.width + (mode == nil ? 0 : calendar.width), height: size.height)
        let host = try ShellHost(mirror, size: full, look: look, takesClicks: true) { session in
            if let mode { session.calendar.view.show(mode) }
            return AnyView(
                HStack(alignment: .top, spacing: 0) {
                    CalendarSettingsView(session: session).frame(width: size.width, height: size.height)
                    if mode != nil {
                        CalendarBrowser(shell: session.calendar, view: session.calendar.view)
                            .frame(width: calendar.width, height: calendar.height)
                    }
                }
                .frame(width: full.width, height: full.height, alignment: .topLeading)
                .background(.background))
        }
        let shell = host.session.calendar
        if calendars { #expect(await waitUntil { shell.catalog.hasCalendars }) }
        if version != nil, apps.contains("calendar"), calendars {
            #expect(await waitUntil { !shell.webLogins.isEmpty })
        }
        try await host.settle(.milliseconds(800))
        return host
    }

    /// The switches from the top.
    private func switches(_ host: ShellHost) -> [NSSwitch] {
        host.views(NSSwitch.self).sorted { top($0) < top($1) }
    }

    private func menus(_ host: ShellHost) -> [NSPopUpButton] {
        let menus = host.views(NSPopUpButton.self).sorted { top($0) < top($1) }
        // SwiftUI fills a menu when it is about to open, which it hears from the button's cell.
        let willShow = NSSelectorFromString("popUpButtonCell:willShowMenu:")
        for button in menus {
            guard let menu = button.menu, let filler = menu.delegate as? NSObject, filler.responds(to: willShow)
            else { continue }
            _ = filler.perform(willShow, with: button.cell, with: menu)
        }
        return menus
    }

    private func top(_ view: NSView) -> CGFloat {
        let frame = view.convert(view.bounds, to: nil)
        return (view.window?.contentView?.bounds.height ?? 0) - frame.maxY
    }

    private func drawing(_ host: ShellHost) throws -> Data {
        let image = try #require(try host.image().cgImage)
        let scale = CGFloat(image.width) / host.window.frame.width
        let part = CGRect(
            x: Self.page.width * scale, y: 0, width: Self.calendar.width * scale, height: Self.calendar.height * scale)
        let cut = try #require(image.cropping(to: part))
        return try #require(NSBitmapImageRep(cgImage: cut).representation(using: .png, properties: [:]))
    }

    private enum Order {
        static let inMail = 0
        static let weekends = 1
        static let weekNumbers = 2
        static let limit = 3
        static let declined = 4
        static let tasks = 5
        static let completed = 6
        static let simple = 7
        static let birthdays = 10
    }

    @Test("each switch changes the calendar beside the page, is kept, and is queued for the web")
    func switching() async throws {
        let host = try await Self.host(beside: .month)
        defer { host.close() }
        let shell = host.session.calendar
        #expect(switches(host).count == 11)
        for (index, isOn) in [
            (Order.weekends, { !shell.display.showsWeekends }), (Order.weekNumbers, { shell.display.showsWeekNumbers }),
        ] as [(Int, () -> Bool)] {
            let before = try drawing(host)
            switches(host)[index].performClick(nil)
            #expect(await waitUntil { isOn() })
            try await host.settle(.milliseconds(500))
            #expect(try drawing(host) != before, "switch \(index) changed nothing to see")
        }
        switches(host)[Order.declined].performClick(nil)
        switches(host)[Order.limit].performClick(nil)
        switches(host)[Order.simple].performClick(nil)
        #expect(await waitUntil { !shell.display.events.showsDeclined && !shell.display.limitsEvents })
        #expect(shell.eventEditor?.skipsQuickEditor == true)
        await shell.settleChoices()
        let login = try #require(try await host.mirror.store.logins().first?.id)
        let rows = try await host.mirror.store.pendingOperations(loginId: login)
        #expect(rows.count == 5 && rows.allSatisfy { $0.kind == OperationKind.calendarSetting.rawValue })

        let next = CalendarShell(store: host.mirror.store)
        await next.load()
        #expect(next.preferences == shell.preferences)
    }

    @Test("the density changes the day's rows")
    func density() async throws {
        let host = try await Self.host(beside: .day)
        defer { host.close() }
        let shell = host.session.calendar
        let before = try drawing(host)
        let menu = try #require(menus(host).first { $0.itemTitles.contains("5 minutes") })
        #expect(menu.itemTitles == ["5 minutes", "10 minutes", "15 minutes", "20 minutes", "30 minutes", "1 hour"])
        try choose("5 minutes", in: menu)
        #expect(await waitUntil { shell.display.density == .fiveMinutes })
        try await host.settle(.milliseconds(500))
        #expect(try drawing(host) != before)
    }

    @Test("completed tasks have a switch only while tasks are shown, and mail's switch hides the calendar there")
    func dependent() async throws {
        let host = try await Self.host()
        defer { host.close() }
        let shell = host.session.calendar
        switches(host)[Order.inMail].performClick(nil)
        #expect(await waitUntil { !shell.isInMail })
        let count = switches(host).count
        switches(host)[Order.tasks].performClick(nil)
        #expect(await waitUntil { !shell.display.events.showsTasks })
        try await host.settle(.milliseconds(500))
        #expect(switches(host).count == count - 1)
        let store = host.mirror.store
        #expect(await eventually { try await store.metaValue(forKey: "calendar.inMail") == "0" })
    }

    @Test("a login's birthday calendar and default calendar")
    func login() async throws {
        let host = try await Self.host()
        defer { host.close() }
        let store = host.mirror.store
        let login = try #require(try await store.logins().first?.id)
        switches(host)[Order.birthdays].performClick(nil)
        #expect(await eventually { try await store.calendars(loginId: login).contains(where: \.isBirthdays) })
        let menu = try #require(menus(host).first { $0.itemTitles.contains("Dragonfly Inn") })
        // Shared, delegated and subscribed ones cannot take invitations. A hidden one can.
        #expect(menu.itemTitles == ["Dragonfly Inn", "Personal", "Old events"])
        #expect(menu.titleOfSelectedItem == "Dragonfly Inn")
        try choose("Personal", in: menu)
        #expect(
            await eventually {
                try await store.calendars(loginId: login).filter(\.isDefaultSchedule).map(\.displayName) == ["Personal"]
            })
        #expect(
            try await store.pendingOperations(loginId: login).map(\.kind) == ["calendarBirthdays", "calendarDefault"])
    }

    @Test("what a server lacks is not there")
    func olderServers() async throws {
        // Choosing the calendar for invitations came with 29.
        let old = try await Self.host(version: "28.0.14")
        #expect(!menus(old).contains { $0.itemTitles.contains("Dragonfly Inn") })
        #expect(old.session.calendar.webLogins.count == 1)
        old.close()

        // Without the Calendar app the choices stay here, and all of them are still made.
        let bare = try await Self.host(apps: [])
        #expect(switches(bare).count == 11 && bare.session.calendar.webLogins.isEmpty)
        switches(bare)[Order.weekends].performClick(nil)
        let shell = bare.session.calendar
        #expect(await waitUntil { !shell.display.showsWeekends })
        await shell.settleChoices()
        let login = try #require(try await bare.mirror.store.logins().first?.id)
        #expect(try await bare.mirror.store.pendingOperations(loginId: login).isEmpty)
        bare.close()

        // Nothing is known yet.
        let unknown = try await Self.host(version: nil)
        #expect(!menus(unknown).contains { $0.itemTitles.contains("Dragonfly Inn") })
        unknown.close()

        // No calendar at all: only what a login has, and birthdays can be switched on.
        let empty = try await Self.host(calendars: false)
        #expect(switches(empty).count == 1)
        empty.close()
    }

    @Test("the options of this Mac go where the reminders read them")
    func alerts() async throws {
        let name = "ws59-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = CalendarAlertSettings(defaults: defaults)
        let host = try ShellHost(
            try await ShellMirror.seed(calendars: false, messages: 1), size: CGSize(width: 600, height: 300),
            takesClicks: true
        ) { _ in AnyView(Form { CalendarAlertSection(settings: settings) }.formStyle(.grouped)) }
        defer { host.close() }
        try await host.settle(.milliseconds(500))
        try choose("30 minutes", in: try #require(menus(host).first))
        switches(host)[1].performClick(nil)
        #expect(await waitUntil { settings.snoozeMinutes == 30 && settings.isQuietDuringMeetings })
        switches(host)[0].performClick(nil)
        #expect(await waitUntil { !settings.showsReminders })
        try await host.settle()
        #expect(menus(host).first?.isEnabled == false)
        let next = CalendarAlertSettings(defaults: defaults)
        #expect(!next.showsReminders && next.snoozeMinutes == 30 && next.isQuietDuringMeetings)
    }

    @Test("Copy puts the address on the pasteboard")
    func copying() async throws {
        let board = NSPasteboard(name: .init("ws59-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let address = try #require(URL(string: "https://cloud.example.invalid/remote.php/dav"))
        let host = try ShellHost(
            try await ShellMirror.seed(calendars: false, messages: 1), size: CGSize(width: 600, height: 120),
            takesClicks: true
        ) { _ in
            AnyView(
                Form { CopyableAddress(title: "CalDAV address", address: address, pasteboard: board) }
                    .formStyle(.grouped))
        }
        defer { host.close() }
        try await host.settle(.milliseconds(500))
        // SwiftUI's button is no control of AppKit's: a click where it is, at the end of the only row.
        try await host.click(NSPoint(x: 545, y: 75))
        #expect(await waitUntil { board.string(forType: .string) == address.absoluteString })
    }

    private func choose(_ title: String, in menu: NSPopUpButton) throws {
        let index = menu.indexOfItem(withTitle: title)
        try #require(index >= 0)
        try #require(menu.menu).performActionForItem(at: index)
    }
}
