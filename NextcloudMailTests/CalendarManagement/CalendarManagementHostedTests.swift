// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailStore
import SwiftUI
import Testing

@testable import NextcloudMail

/// The calendar list in a window that is on no display: keys and clicks in, rows of the mirror out.
@Suite("Calendar management: hosted", .serialized)
@MainActor
struct CalendarManagementHostedTests {
    private func open(_ f: CalendarManagementFixture) async throws -> ShellHost {
        f.shell.visibility = RecordingVisibilityWriter(store: f.store)
        let host = try ShellHost(
            try await ShellMirror.seed(calendars: false, messages: 1), size: CGSize(width: 260, height: 700),
            takesClicks: true
        ) { _ in AnyView(CalendarSidebar(shell: f.shell, view: f.shell.view)) }
        try await host.settle()
        return host
    }

    private func views<V: NSView>(_ type: V.Type, in window: NSWindow) -> [V] {
        func all(_ view: NSView) -> [V] {
            ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap(all)
        }
        return window.contentView.map(all) ?? []
    }

    private func sheet(_ host: ShellHost) async throws -> NSWindow {
        #expect(await waitUntil { host.window.attachedSheet != nil })
        try await host.settle()
        return try #require(host.window.attachedSheet)
    }

    private func press(_ key: String, _ code: UInt16, in window: NSWindow) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
        #expect(window.performKeyEquivalent(with: event))
    }

    private func type(_ text: String, in window: NSWindow) throws {
        let field = try #require(views(NSTextField.self, in: window).first { $0.isEditable })
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    @Test("a typed name and Return make a calendar in the mirror")
    func create() async throws {
        let f = try await CalendarManagementFixture()
        let host = try await open(f)
        defer { host.close() }
        f.center.open(.new(login: f.sessionId), in: f.shell.view)
        let sheet = try await sheet(host)
        try type("Garden", in: sheet)
        try await host.settle()
        try press("\r", 36, in: sheet)
        #expect(await waitUntil { f.catalogLogin.calendars.contains { $0.name == "Garden" } })
        #expect(await waitUntil { host.window.attachedSheet == nil })
        #expect(try await f.rows().count == 1)
    }

    @Test("Escape leaves the calendar as it was")
    func cancel() async throws {
        let f = try await CalendarManagementFixture()
        let host = try await open(f)
        defer { host.close() }
        f.center.open(.edit(f.own), in: f.shell.view)
        let sheet = try await sheet(host)
        #expect(await waitUntil { !views(NSTextField.self, in: sheet).filter(\.isEditable).isEmpty })
        try type("Garden", in: sheet)
        try await host.settle()
        try press("\u{1B}", 53, in: sheet)
        #expect(await waitUntil { host.window.attachedSheet == nil })
        #expect(try await f.record(f.own).displayName == "Dragonfly Inn")
        #expect(try await f.rows().isEmpty)
    }

    @Test("deleting asks with the whole truth, and only the button deletes", arguments: ["Cancel", "Delete"])
    func delete(_ answer: String) async throws {
        let f = try await CalendarManagementFixture()
        let host = try await open(f)
        defer { host.close() }
        await f.center.askToRemove(try f.info(f.own), in: f.shell.view)
        let alert = try await sheet(host)
        let removal = try #require(f.center.question?.removal)
        let texts = views(NSTextField.self, in: alert).map(\.stringValue)
        #expect(texts.contains(removal.title) && texts.contains(removal.message))
        let button = try #require(views(NSButton.self, in: alert).first { $0.title == answer })
        button.performClick(nil)
        #expect(await waitUntil { host.window.attachedSheet == nil && f.center.question == nil })
        if answer == "Delete" {
            #expect(await waitUntil { f.center.removed.count == 1 && f.center.find(f.own) == nil })
        } else {
            #expect(try await f.rows().isEmpty && f.center.find(f.own) != nil)
        }
    }

    @Test("a calendar in a group one can order can be dragged, a delegated one cannot")
    func drag() async throws {
        let f = try await CalendarManagementFixture()
        let host = try await open(f)
        defer { host.close() }
        let table = try #require(views(NSTableView.self, in: host.window).first)
        let canDrag = (0..<table.numberOfRows).map { row in
            let row = (row, table.rect(ofRow: row))
            return table.canDragRows(with: [row.0], at: NSPoint(x: row.1.midX, y: row.1.midY))
        }
        // Headings are rows too: My calendars, two, Shared with me, one, Delegated, one, Subscriptions, one.
        #expect(Array(canDrag.prefix(9)) == [false, true, true, false, true, false, false, false, true])
    }
}
