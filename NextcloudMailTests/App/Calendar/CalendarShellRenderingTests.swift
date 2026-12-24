// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailStore
import SwiftUI
import Testing

@testable import NextcloudMail

/// Pictures for a person to look at, so off unless asked for:
///
/// ```
/// TEST_RUNNER_NCM_SHELL_RENDER=1 xcodebuild … test -only-testing:NextcloudMailTests/CalendarShellRenderingTests
/// ```
///
/// The files go to `ncmail-shell` in the sandbox's temporary directory.
@Suite(
    "Calendar shell: rendering", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_SHELL_RENDER"] != nil))
@MainActor
struct CalendarShellRenderingTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-shell")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private static let dark = ShellHost.Look(appearance: .darkAqua)
    private static let arabic = ShellHost.Look(isRightToLeft: true, locale: Locale(identifier: "ar"))

    private func host(
        _ mirror: ShellMirror, width: CGFloat = 1_440, look: ShellHost.Look = .init(), selects: Bool = true
    ) async throws -> ShellHost {
        let host = try ShellHost(mirror, size: CGSize(width: width, height: 860), look: look)
        host.session.navigation.select(.mailbox(mirror.inboxId))
        #expect(await waitUntil { ((try? host.messageTable().numberOfRows) ?? 0) >= 60 })
        if selects { try host.messageTable().selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false) }
        try await host.settle(.seconds(1))
        return host
    }

    private func save(_ host: ShellHost, _ name: String, window: NSWindow? = nil) async throws {
        try await host.settle(.seconds(1))
        let picture = try host.image(of: window)
        try #require(picture.representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    @Test func panel() async throws {
        let mirror = try await ShellMirror.seed()
        for (name, width, look) in [
            ("panel-wide", 1_440.0, ShellHost.Look()), ("panel-narrow", 1_050, .init()),
            ("panel-wide-dark", 1_440, Self.dark), ("panel-wide-rtl", 1_440, Self.arabic),
            ("panel-narrow-rtl", 1_050, Self.arabic),
        ] {
            let host = try await host(mirror, width: width, look: look)
            defer { host.close() }
            if name == "panel-wide" { try await save(host, "mail-with-calendars") }
            host.session.calendar.setAgendaOpen(true)
            // Off a display the animation takes longer to end.
            try await host.settle(.seconds(3))
            try await save(host, name)
        }
    }

    @Test func panelWithoutAMessage() async throws {
        let host = try ShellHost(try await ShellMirror.seed(), size: CGSize(width: 1_440, height: 860))
        defer { host.close() }
        #expect(await waitUntil { host.session.calendar.catalog.hasCalendars })
        try await save(host, "no-message")
        host.session.calendar.setAgendaOpen(true)
        try await save(host, "panel-no-message")
    }

    @Test func panelWithInvitation() async throws {
        let host = try await host(try await ShellMirror.seed())
        defer { host.close() }
        let shell = host.session.calendar
        shell.setAgendaOpen(true)
        let message = try #require(host.mirror.messageIds.first)
        shell.focus.messageOpened(message)
        let tomorrow = try #require(shell.clock.calendar.date(byAdding: .day, value: 1, to: shell.focus.date))
        shell.focus.suggest(day: shell.clock.day(of: tomorrow), for: message)
        shell.focus.propose(
            CalendarGridItem(
                id: "invitation", title: "Menu tasting", start: tomorrow.addingTimeInterval(9.5 * 3_600),
                end: tomorrow.addingTimeInterval(11 * 3_600), color: .init(red8: 0, green8: 130, blue8: 201),
                hasAttendees: true, location: "Kitchen"), for: message)
        try await save(host, "panel-invitation")
    }

    @Test func full() async throws {
        let mirror = try await ShellMirror.seed(logins: 2)
        for (suffix, look) in [("", ShellHost.Look()), ("-dark", Self.dark), ("-rtl", Self.arabic)] {
            let host = try await host(mirror, look: look)
            defer { host.close() }
            let shell = host.session.calendar
            shell.toggleCalendar(host.session.navigation)
            for mode in [CalendarGridMode.week, .month] {
                shell.view.show(mode)
                try await save(host, "full-\(mode.rawValue)\(suffix)")
            }
            guard suffix.isEmpty else { continue }
            shell.visibility = RecordingVisibilityWriter(store: mirror.store)
            shell.view.show(.list)
            try await save(host, "full-list-with-checkboxes")
            shell.toggleCalendar(host.session.navigation)
            try await save(host, "back-in-mail")
        }
    }

    @Test func summary() async throws {
        for (name, look) in [("summary", ShellHost.Look()), ("summary-rtl", Self.arabic)] {
            let host = try await host(try await ShellMirror.seed(logins: 2), look: look)
            defer { host.close() }
            let shell = host.session.calendar
            shell.view.show(.week)
            host.session.navigation.setShowingCalendar(true)
            try await host.settle(.seconds(1))
            let source = shell.makeSource()
            let dates = CalendarGridDates(CalendarGridConfiguration(calendar: shell.clock.calendar))
            source.show(
                CalendarEventsQuery(
                    interval: dates.interval(for: .week, containing: shell.view.date), timeZone: shell.clock.timeZone,
                    logins: shell.catalog.logins))
            #expect(await waitUntil { !source.snapshot.items.isEmpty })
            shell.view.selection = .item(try source.snapshot.item("Supplier meeting").id)
            try await save(host, "\(name)-window")
            let popover = try #require(host.window.childWindows?.first)
            try await save(host, name, window: popover)
            let frames = [host.window.frame, popover.frame].map { NSStringFromRect($0) }
            try frames.joined(separator: "\n").write(
                to: folder.appending(path: "\(name).txt"), atomically: true, encoding: .utf8)
        }
    }

    @Test func noCalendars() async throws {
        let host = try await host(try await ShellMirror.seed(calendars: false))
        defer { host.close() }
        try await save(host, "no-calendars-mail")
        host.session.navigation.setShowingCalendar(true)
        try await save(host, "no-calendars-full")
    }

    @Test func calendarWindow() async throws {
        let mirror = try await ShellMirror.seed(logins: 2)
        let host = try ShellHost(mirror, size: CGSize(width: 1_000, height: 720)) { session in
            AnyView(CalendarWindow(shell: session.calendar, request: session.calendar.newWindow()))
        }
        defer { host.close() }
        try await save(host, "calendar-window")
    }
}
