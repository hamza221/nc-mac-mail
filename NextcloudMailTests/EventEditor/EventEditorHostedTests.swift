// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailStore
import SwiftUI
import Testing

@testable import NextcloudMail

/// The editor in a window that is on no display: keys in, rows of the mirror out.
@Suite("Event editor: hosted", .serialized)
@MainActor
struct EventEditorHostedTests {
    private static let hour = ["DTSTART:20270112T090000Z", "DTEND:20270112T100000Z"]

    private func open(_ fixture: CalendarEditingFixture) async throws -> (BrowserHost, EventEditorCenter) {
        let center = EventEditorCenter(shell: fixture.shell, mirror: fixture.mirror.store) { true }
        fixture.shell.editor = center
        return (try await BrowserHost(fixture), center)
    }

    private func popover(_ browser: BrowserHost) async throws -> NSWindow {
        #expect(await waitUntil { browser.host.window.childWindows?.count == 1 })
        let window = try #require(browser.host.window.childWindows?.first)
        try await browser.host.settle()
        return window
    }

    private func titleField(in window: NSWindow) -> NSTextField? {
        func all(_ view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(all)
        }
        return window.contentView.map(all)?.first { $0.isEditable && $0.placeholderString == "Title" }
    }

    private func type(_ text: String, in window: NSWindow) throws {
        let field = try #require(titleField(in: window))
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    private func save(_ window: NSWindow) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(window.performKeyEquivalent(with: event))
    }

    @Test("a drag over empty time and a typed title make an event in the mirror")
    func create() async throws {
        let fixture = try await CalendarEditingFixture()
        let (browser, center) = try await open(fixture)
        defer { browser.host.close() }
        try await browser.drag(browser.point(1, hour: 9.1), to: browser.point(1, hour: 10.6))
        let window = try await popover(browser)
        try type("Menu tasting", in: window)
        #expect(await waitUntil { center.session?.model.draft.title == "Menu tasting" })
        try save(window)
        #expect(await eventually { try await fixture.starts("Menu tasting") == ["2027-01-12 09:00"] })
        #expect(await waitUntil { center.session == nil })
        #expect(try await fixture.rows().count == 1)
        #expect(await waitUntil { (browser.host.window.childWindows ?? []).isEmpty })
    }

    @Test("a click opens an event for reading, and a changed title is saved to the same event")
    func change() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add("a", Self.hour + ["SUMMARY:Dentist", "X-KEEP:1"], to: fixture.calendar)
        let (browser, center) = try await open(fixture)
        defer { browser.host.close() }
        try await browser.host.click(browser.point(1, hour: 10.5))
        let window = try await popover(browser)
        let model = try #require(center.session?.model)
        #expect(!model.isEditing)
        #expect(titleField(in: window) == nil)
        model.isEditing = true
        #expect(await waitUntil { titleField(in: window) != nil })
        try type("Dentist, again", in: window)
        #expect(await waitUntil { model.hasChanges })
        try save(window)
        #expect(await eventually { try await fixture.stored("a").lines("SUMMARY") == ["SUMMARY:Dentist\\, again"] })
        #expect(try await fixture.stored("a").lines("X-KEEP") == ["X-KEEP:1"])
        #expect(await waitUntil { center.session == nil && fixture.shell.view.selection == nil })
    }

    @Test("opening another event moves the editor and the selection to it")
    func switching() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add("a", Self.hour + ["SUMMARY:Dentist"], to: fixture.calendar)
        try await fixture.mirror.add(
            "b", ["DTSTART:20270113T090000Z", "DTEND:20270113T100000Z", "SUMMARY:Florist"], to: fixture.calendar)
        let (browser, center) = try await open(fixture)
        defer { browser.host.close() }
        let florist = try await fixture.event("Florist").1.id
        // A popover also closes when any other window opens, one of another suite's included, so one
        // of a few tries has to do.
        var isOpen = false
        for _ in 0..<4 where !isOpen {
            _ = center.requestClose()
            try await browser.host.settle()
            try await browser.host.click(browser.point(1, hour: 10.5))
            #expect(await waitUntil { center.session?.model.draft.title == "Dentist" })
            try await browser.host.settle()
            try await browser.host.click(browser.point(2, hour: 10.5))
            #expect(await waitUntil { center.session?.model.draft.title == "Florist" })
            try await browser.host.settle()
            isOpen =
                fixture.shell.view.selection == .item(florist) && browser.host.window.childWindows?.count == 1
        }
        #expect(isOpen)
        #expect(center.requestClose())
        #expect(await waitUntil { fixture.shell.view.selection == nil })
    }

    @Test("taking the selection away closes an event, and asks first when it was changed")
    func deselecting() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add("a", Self.hour + ["SUMMARY:Dentist"], to: fixture.calendar)
        let (browser, center) = try await open(fixture)
        defer { browser.host.close() }
        let id = try await fixture.event("Dentist").1.id
        fixture.shell.view.selection = .item(id)
        #expect(await waitUntil { center.session != nil })
        try await browser.host.settle()
        center.session?.model.draft.title = "Doctor"
        fixture.shell.view.selection = nil
        #expect(await waitUntil { center.session?.model.question == .discard })
        #expect(await waitUntil { fixture.shell.view.selection == .item(id) })
        center.session?.model.discard()
        #expect(await waitUntil { center.session == nil })
        #expect(try await fixture.starts("Dentist") == ["2027-01-12 10:00"])
    }
}
