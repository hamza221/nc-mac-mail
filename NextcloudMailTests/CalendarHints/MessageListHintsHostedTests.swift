// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NCMailStore
import NextcloudUI
import SwiftUI
import Testing

@testable import NextcloudMail

/// The calendar in the message list and its menus, in the app's own main window.
@Suite("Calendar hints in the message list: hosted", .serialized)
@MainActor
struct MessageListHintsHostedTests {
    /// The menu a right click on the row of a message shows.
    private func menu(_ host: ShellHost, on message: Int64) async throws -> NSMenu {
        let table = try host.messageTable()
        let sections = try #require(host.session.triage.listStore).sections
        // Every section starts with a row for its title, if it has one.
        let rows = sections.flatMap { ($0.title == nil ? [] : [Int64(-1)]) + $0.rows.map(\.id) }
        let row = try #require(rows.firstIndex(of: message))
        let frame = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: host.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let hit = try #require(host.window.contentView?.hitTest(point))
        var view: NSView? = hit
        while let current = view {
            if let menu = current.menu(for: event) {
                menu.update()
                if !menu.items.isEmpty { return menu }
            }
            view = current.superview
        }
        throw Missing()
    }

    private struct Missing: Error {}

    @Test("a row says when its invitation is and what is in the way, and its menu answers it")
    func invitation() async throws {
        let mail = try await HintMirror()
        let id = try await mail.invite(day: 5)
        let host = try await mail.host()
        defer { host.close() }
        let shell = host.session.calendar
        let invitations = try #require(host.session.triage.listStore).invitations
        #expect(await waitUntil { invitations.chip(id)?.answer == .needed })
        #expect(invitations.chips.count == 1)
        try await host.settle()
        #expect(Spoken.has("Needs answer", in: host.window), "\(Spoken.labels(host.window))")

        // The mirror has something else then now.
        try await mail.event("Flour delivery", ["DTSTART:\(HintMirror.day(5))T100000", "DURATION:PT1H"])
        #expect(await waitUntil { invitations.chip(id)?.clashes.map(\.title) == ["Flour delivery"] })
        try await host.settle()
        #expect(Spoken.has("Flour delivery", in: host.window))

        let menu = try await menu(host, on: id)
        #expect(Array(menu.titles.prefix(3)) == ["Accept", "Maybe", "Decline"])
        try menu.choose("Accept")
        #expect(await waitUntil { invitations.chip(id)?.answer == .accepted })
        #expect(try await mail.store.calendarObjects(uid: "tasting", loginId: mail.loginId).count == 1)
        #expect(try await mail.store.pendingOperations(loginId: mail.loginId).count == 1)
        try await host.settle()
        #expect(Spoken.has("Accepted", in: host.window))

        shell.setShowsCalendarInMail(false)
        #expect(await waitUntil { invitations.chips.isEmpty && invitations.today.isEmpty })
        try await host.settle()
        #expect(!Spoken.has("Accepted", in: host.window))
        let quiet = try await self.menu(host, on: id).titles
        #expect(!quiet.contains("Accept") && !quiet.isEmpty, "\(quiet)")
    }

    @Test("an answer that cannot be queued is said, and the chip stays")
    func refusedAnswer() async throws {
        let mail = try await HintMirror()
        let id = try await mail.invite(day: 5)
        let host = try await mail.host()
        defer { host.close() }
        let shell = host.session.calendar
        let invitations = try #require(host.session.triage.listStore).invitations
        #expect(await waitUntil { invitations.chip(id) != nil })
        shell.writer = { _ in nil }
        #expect(await invitations.answer(id, as: .accepted, shell: shell) != nil)
        #expect(await invitations.answer(-1, as: .accepted, shell: shell) != nil)
        #expect(invitations.chip(id)?.answer == .needed)
    }

    @Test("Plan Time opens the editor on a free half hour, invites nobody, and is gone with the switch")
    func planTime() async throws {
        let mail = try await HintMirror()
        let host = try await mail.host()
        defer { host.close() }
        let shell = host.session.calendar
        let editor = CalendarTasksTests.RecordingEditor()
        shell.editor = editor
        try await host.settle()
        let rota = mail.mirror.messageIds[1]
        try await menu(host, on: rota).choose("Plan Time for This Message")
        #expect(await waitUntil { editor.seed != nil })
        let seed = try #require(editor.seed)
        #expect(seed.title == "Front desk rota" && seed.attendees.isEmpty && seed.messageId != nil)
        let (start, end) = (try #require(seed.start), try #require(seed.end))
        #expect(start > .now && end.timeIntervalSince(start) == 1_800)
        let busy = try #require(await shell.busyTimes(in: DateInterval(start: start, end: end)))
        #expect(busy.allSatisfy { !$0.intersects(DateInterval(start: start + 1, end: end - 1)) })
        #expect(try await mail.store.pendingOperations(loginId: mail.loginId).isEmpty)

        shell.setShowsCalendarInMail(false)
        try await host.settle()
        #expect(try await !menu(host, on: rota).titles.contains("Plan Time for This Message"))
    }

    @Test("Snooze offers the end of today's events and the morning of the invitation")
    func snooze() async throws {
        let mail = try await HintMirror()
        let id = try await mail.invite(day: 5)
        let host = try await mail.host()
        defer { host.close() }
        let invitations = try #require(host.session.triage.listStore).invitations
        #expect(await waitUntil { invitations.chip(id) != nil && !invitations.today.isEmpty })
        #expect(invitations.today.map(\.title).contains("Supplier meeting"))
        #expect(!invitations.today.map(\.title).contains("Winter fair"), "an all-day event has no end to wait for")
        try await host.settle()
        // The menu does this itself, once it is on screen.
        host.session.triage.adopt([id])
        let snooze = try #require(try await menu(host, on: id).item(titled: "Snooze").submenu)
        snooze.update()
        #expect(snooze.titles.contains { $0.hasPrefix("The morning of the event \u{2013} ") }, "\(snooze.titles)")
        let ahead = invitations.today.filter { $0.end > .now }.prefix(2)
        #expect(snooze.titles.filter { $0.hasPrefix("After “") }.count == ahead.count)
    }
}
