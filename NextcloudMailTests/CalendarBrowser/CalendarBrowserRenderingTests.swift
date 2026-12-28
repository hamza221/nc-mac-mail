// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import SwiftUI
import Testing

@testable import NextcloudMail

/// Pictures for a person to look at, so off unless asked for:
///
/// ```
/// TEST_RUNNER_NCM_BROWSER_RENDER=1 xcodebuild … test -only-testing:NextcloudMailTests/CalendarBrowserRenderingTests
/// ```
///
/// The files go to `ncmail-browser` in the sandbox's temporary directory.
@Suite(
    "Calendar browser: rendering", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_BROWSER_RENDER"] != nil))
@MainActor
struct CalendarBrowserRenderingTests {
    private let folder: URL
    private static let looks: [(String, ShellHost.Look)] = [
        ("", .init()), ("-dark", .init(appearance: .darkAqua)),
        ("-rtl", .init(isRightToLeft: true, locale: Locale(identifier: "ar"))),
    ]

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-browser")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func save(_ host: ShellHost, _ name: String, window: NSWindow? = nil) async throws {
        try await host.settle(.seconds(1))
        window?.orderBack(nil)
        try #require(try host.image(of: window).representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    /// The summary of an event. It closes by itself when another window opens, also one of the user's,
    /// so more than one try may be needed.
    private func savePopover(_ host: ShellHost, _ name: String, of id: CalendarGridItem.ID) async throws {
        let view = host.session.calendar.view
        for _ in 0..<5 where host.window.childWindows?.isEmpty ?? true {
            view.selection = nil
            try await host.settle()
            view.selection = .item(id)
            try await host.settle(.milliseconds(800))
        }
        try await host.settle(.seconds(1))
        let popover = try #require(host.window.childWindows?.first)
        // Drawn by its views: the window server gives nothing for a popover that is on no display.
        let content = try #require(popover.contentView)
        let image = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: image)
        try #require(image.representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    private static func day(_ offset: Int) -> String {
        let day = CivilDay(Calendar.current.date(byAdding: .day, value: offset, to: .now) ?? .now, in: .current)
        return String(format: "%04d%02d%02d", day.year, day.month, day.day)
    }

    /// The shell's mirror with tasks, a Deck board, a server that has their apps, and a queue.
    private func mirror() async throws -> (ShellMirror, login: Int64) {
        let mirror = try await ShellMirror.seed()
        let store = mirror.store
        let login = try #require(try await store.logins().first?.id)
        func calendar(_ path: String, _ name: String, _ color: String, _ position: Int) async throws -> Int64 {
            try #require(
                try await store.upsert(
                    calendar: CalendarRecord(
                        loginId: login, url: "/calendars/lorelai/\(path)/", displayName: name, color: color,
                        supportsTasks: true, position: position, fetchedAt: 0)
                ).id)
        }
        let tasks = try await calendar("todo", "To do", "#7C31A8", 6)
        let board = try await calendar("app-generated--deck--board-7", "Opening", "#D09E6D", 7)
        for (uid, lines, target) in [
            ("t1", ["SUMMARY:Order flour"], tasks),
            ("t2", ["SUMMARY:Fix the porch light", "PERCENT-COMPLETE:40"], tasks),
            ("t3", ["SUMMARY:Pay Luke", "DUE:\(Self.day(0))T120000", "STATUS:COMPLETED"], tasks),
            ("t4", ["SUMMARY:Call the florist", "DUE:\(Self.day(1))T110000"], tasks),
            ("card-1", ["SUMMARY:Choose linen"], board),
            (
                "card-2",
                [
                    "SUMMARY:Paint the lobby", "DUE:\(Self.day(0))T163000", "CATEGORIES:Rooms,Urgent",
                    "DESCRIPTION:Two coats\\, the pale green from the sample.",
                ], board
            ),
        ] {
            try await CalendarMirrorFixture.write(
                uid, lines, component: "VTODO", others: [], to: target, in: store, own: [])
        }
        try await store.save(
            serverSnapshot: ServerSnapshotRecord(
                loginId: login, serverVersion: "36.0.0", apps: ["deck"], checkedAt: 0))
        return (mirror, login)
    }

    private func host(_ mirror: ShellMirror, look: ShellHost.Look, mode: CalendarGridMode) async throws -> ShellHost {
        let host = try ShellHost(mirror, size: CGSize(width: 1_300, height: 820), look: look)
        let shell = host.session.calendar
        let queue = MutationQueue(store: mirror.store)
        shell.writer = { _ in queue.calendar }
        host.session.navigation.select(.mailbox(mirror.inboxId))
        #expect(await waitUntil { shell.catalog.hasCalendars })
        shell.view.show(mode)
        host.session.navigation.setShowingCalendar(true)
        try await host.settle(.seconds(1))
        return host
    }

    private func entry(
        _ title: String, _ shell: CalendarShell, _ mirror: ShellMirror
    ) async throws -> (
        CalendarEventEntry, CalendarGridItem
    ) {
        let today = shell.clock.today.start(in: shell.clock.timeZone)
        let query = CalendarEventsQuery(
            interval: DateInterval(start: today, duration: 86_400), timeZone: shell.clock.timeZone,
            logins: shell.catalog.logins)
        let objects = try await mirror.store.calendarObjects(overlapping: 0..<4_000_000_000)
        let snapshot = try #require(await CalendarExpander().snapshot(of: objects, for: query))
        let item = try snapshot.item(title)
        return (try #require(snapshot.entries[item.id]), item)
    }

    @Test func views() async throws {
        let (mirror, _) = try await mirror()
        for (suffix, look) in Self.looks {
            let host = try await host(mirror, look: look, mode: .day)
            defer { host.close() }
            for mode in CalendarViewState.modes {
                host.session.calendar.view.show(mode)
                try await save(host, "view-\(mode.rawValue)\(suffix)")
            }
        }
    }

    @Test func panels() async throws {
        let (mirror, _) = try await mirror()
        for (suffix, look) in Self.looks {
            let host = try await host(mirror, look: look, mode: .week)
            defer { host.close() }
            let view = host.session.calendar.view
            view.isShowingTasks = true
            try await save(host, "tasks\(suffix)")
            view.searchText = "sookie linen fair"
            try await save(host, "search\(suffix)")
            view.searchText = "nothing like it"
            if suffix.isEmpty { try await save(host, "search-nothing") }
        }
    }

    @Test func questionNoticeAndCard() async throws {
        let (mirror, login) = try await mirror()
        try await CalendarMirrorFixture.write(
            "weekly",
            [
                "SUMMARY:Kitchen meeting", "DTSTART:\(Self.day(-7))T150000", "DURATION:PT1H", "RRULE:FREQ=WEEKLY",
                "ORGANIZER:mailto:lorelai@example.invalid",
                "ATTENDEE;CN=Sookie St. James;PARTSTAT=ACCEPTED:mailto:sookie@example.invalid",
                "ATTENDEE;CN=Jackson:mailto:jackson@example.invalid",
                "ATTENDEE;CN=Michel:mailto:michel@example.invalid",
                "ATTENDEE;CN=Derek:mailto:derek@example.invalid", "ATTENDEE;CN=Tobin:mailto:tobin@example.invalid",
            ], component: "VEVENT", others: [],
            to: try #require(try await mirror.store.calendars(loginId: login).first?.id), in: mirror.store,
            own: ["lorelai@example.invalid"])
        for (suffix, look) in Self.looks {
            let host = try await host(mirror, look: look, mode: .week)
            defer { host.close() }
            let shell = host.session.calendar
            let changes = CalendarChanges(shell: shell, isBesideMail: false, noticeLife: .seconds(600))
            let (event, item) = try await entry("Kitchen meeting", shell, mirror)
            let later = CalendarGridRange(
                start: item.start.addingTimeInterval(7_200), end: item.end.addingTimeInterval(7_200), isAllDay: false)
            await changes.change(event, item: item, to: later, isResize: false)
            let question = try #require(changes.question)
            let labels = CalendarGridLabels(calendar: shell.clock.calendar, locale: look.locale)
            let sheet = try ShellHost(mirror, size: CGSize(width: 390, height: 420), look: look, takesClicks: true) {
                _ in
                AnyView(CalendarQuestionSheet(question: question, labels: labels) { _ in })
            }
            try await save(sheet, "question\(suffix)")
            sheet.close()
            await changes.answer(question, nil)

            try await savePopover(
                host, "deck-card\(suffix)", of: try await entry("Paint the lobby", shell, mirror).1.id)
            shell.view.selection = nil

            // Only the look of it; nothing is queued from here.
            await changes.answer(question, .occurrence)
            let notice = try #require(changes.notice)
            let bar = try ShellHost(mirror, size: CGSize(width: 700, height: 90), look: look, takesClicks: true) { _ in
                AnyView(CalendarNoticeBar(notice: notice, changes: changes, labels: labels))
            }
            try await save(bar, "notice\(suffix)")
            bar.close()
            shell.history.undo()
            try await host.settle(.seconds(1))
        }
    }

    @Test func conflict() async throws {
        for (suffix, look) in Self.looks {
            let (mirror, login) = try await mirror()
            let host = try await host(mirror, look: look, mode: .week)
            defer { host.close() }
            let shell = host.session.calendar
            let changes = CalendarChanges(shell: shell, isBesideMail: false)
            let (event, item) = try await entry("Town meeting", shell, mirror)
            let earlier = CalendarGridRange(
                start: item.start.addingTimeInterval(-7_200), end: item.end.addingTimeInterval(-7_200), isAllDay: false)
            await changes.change(event, item: item, to: earlier, isResize: false)
            #expect(changes.failure == nil && changes.question == nil)
            let object = try #require(try await mirror.store.calendarObject(id: event.event.objectId))
            let theirs = object.ics.replacing(/DTSTART[^\r\n]*/, with: "DTSTART:\(Self.day(1))T190000")
            let conflicts = shell.conflicts
            try await CalendarConflictsTests.park(mirror.store, login: login, reason: .time, server: theirs)
            #expect(await waitUntil { conflicts.items.count == 1 })
            try await save(host, "conflict-window\(suffix)")
            let (_, now) = try await entry("Town meeting", shell, mirror)
            try await savePopover(host, "conflict-summary\(suffix)", of: now.id)
            let sheet = try ShellHost(mirror, size: CGSize(width: 520, height: 420), look: look, takesClicks: true) {
                _ in
                AnyView(CalendarConflictSheet(conflicts: conflicts, clock: shell.clock))
            }
            try await save(sheet, "conflict\(suffix)")
            sheet.close()
        }
    }

    @Test func mailSearch() async throws {
        let (mirror, _) = try await mirror()
        for (suffix, look) in Self.looks {
            let host = try await host(mirror, look: look, mode: .week)
            defer { host.close() }
            host.session.navigation.setShowingCalendar(false)
            host.session.search.scope = .allMail
            host.session.search.text = "meeting"
            try await save(host, "mail-search\(suffix)")
        }
    }

    @Test func legend() async throws {
        let (mirror, _) = try await mirror()
        let host = try ShellHost(mirror, size: CGSize(width: 620, height: 460), takesClicks: true) { _ in
            AnyView(CalendarGridLegend().padding())
        }
        defer { host.close() }
        try await save(host, "legend")
    }
}
