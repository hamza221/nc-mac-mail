// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailStore
import NCMailSync
import SwiftUI
import Testing

@testable import NextcloudMail

/// The editor in a window that is on no display: a name typed in, lines of the stored event out.
@Suite("Attendees: hosted", .serialized)
@MainActor
struct AttendeeHostedTests {
    private func host(
        _ fixture: AttendeeFixture, _ model: EventEditorModel, isFull: Bool
    ) async throws -> ShellHost {
        let center = fixture.editor.center
        let size = isFull ? FullEventEditor.size : CGSize(width: QuickEventEditor.popoverWidth, height: 760)
        let host = try ShellHost(
            try await ShellMirror.seed(calendars: false, messages: 1), size: size, takesClicks: true
        ) { _ in
            AnyView(
                Group {
                    if isFull {
                        FullEventEditor(center: center, model: model)
                    } else {
                        QuickEventEditor(center: center, model: model)
                    }
                }
                .frame(width: size.width, height: size.height, alignment: .top))
        }
        try await host.settle(.milliseconds(500))
        return host
    }

    /// The field, being typed in.
    ///
    /// The quick editor puts the focus on its title when it appears, on a busy machine after the first
    /// letters here.
    @discardableResult
    private func field(in host: ShellHost) throws -> NSTextField {
        let field = try #require(
            host.views(NSTextField.self).first {
                $0.isEditable && $0.placeholderString?.hasPrefix("Add a person") == true
            })
        // Asking for what it has already would end the editing first, and SwiftUI believes that.
        if field.currentEditor() == nil { #expect(host.window.makeFirstResponder(field)) }
        return field
    }

    private func type(_ text: String, in host: ShellHost) throws {
        let field = try field(in: host)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    private func press(_ code: UInt16, _ characters: String, in host: ShellHost) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: host.window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        host.window.sendEvent(event)
    }

    /// Every element in the window with what it says, asked the way VoiceOver does.
    ///
    /// SwiftUI's elements answer the messages without adopting `NSAccessibilityProtocol`, and SwiftUI builds
    /// them only once something announces itself as an assistive technology would.
    private func elements(in host: ShellHost) -> [(element: AnyObject, words: String)] {
        NSApp.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        func collect(_ element: AnyObject) -> [(AnyObject, String)] {
            let words = [#selector(NSView.accessibilityLabel), #selector(NSView.accessibilityValue)].compactMap {
                element.responds(to: $0) ? element.perform($0)?.takeUnretainedValue() as? String : nil
            }
            let children =
                element.perform(#selector(NSView.accessibilityChildren))?.takeUnretainedValue() as? [AnyObject]
            return [(element, words.joined(separator: ", "))] + (children ?? []).flatMap(collect)
        }
        return host.window.contentView.map(collect) ?? []
    }

    private func isShown(_ words: String, in host: ShellHost) -> Bool {
        elements(in: host).contains { $0.words.contains(words) }
    }

    /// Presses the first element that says so, as VoiceOver would.
    private func press(_ words: String, in host: ShellHost) throws {
        let found = elements(in: host).filter { $0.words.contains(words) }.map(\.element)
        let button = try #require(found.first { $0.responds(to: #selector(NSView.accessibilityPerformPress)) })
        _ = button.perform(#selector(NSView.accessibilityPerformPress))
    }

    @Test("a typed name finds a contact and a user, and Return adds them", arguments: [false, true])
    func typing(isFull: Bool) async throws {
        let fixture = try await AttendeeFixture()
        try await fixture.contact("Sookie St. James", [AttendeeFixture.sookie])
        try await fixture.answer(
            .principalSearch, "so", [FoundPrincipal(userId: "sol", name: "Sol", email: "sol@example.invalid")])
        let model = try await fixture.new()
        let host = try await host(fixture, model, isFull: isFull)
        defer { host.close() }
        try type("so", in: host)
        #expect(await waitUntil { isShown("Sookie St. James", in: host) && isShown("Sol", in: host) })
        try await host.settle()
        try field(in: host)
        try press(36, "\r", in: host)
        #expect(await waitUntil { model.draft.allGuests.map(\.email) == [AttendeeFixture.sookie] })
        #expect(await waitUntil { !isShown("People found", in: host) })

        // The second one, with the arrow, in the field that is still the one being typed in. Sookie is on
        // the event and not found again.
        #expect(host.views(NSTextField.self).contains { $0.currentEditor() != nil && $0.stringValue.isEmpty })
        try type("so", in: host)
        #expect(await waitUntil { isShown("sol@example.invalid", in: host) })
        try await host.settle()
        try press(125, "\u{F701}", in: host)
        // Two keys in one turn of the run loop are more than SwiftUI or a finger does.
        try await host.settle()
        try field(in: host)
        try press(36, "\r", in: host)
        #expect(
            await waitUntil { model.draft.allGuests.map(\.email) == [AttendeeFixture.sookie, "sol@example.invalid"] })

        await model.save(.occurrence)
        let event = try await fixture.editor.event(in: fixture.inn)
        #expect(event.attendees.map(\.email) == [AttendeeFixture.sookie, "sol@example.invalid"])
        #expect(event.organizer?.email == AttendeeFixture.me)
    }

    @Test("an address nobody knows is added as it was typed, and Escape only empties the field")
    func address() async throws {
        let fixture = try await AttendeeFixture()
        let model = try await fixture.new()
        let host = try await host(fixture, model, isFull: false)
        defer { host.close() }
        try type("rory@yale.invalid", in: host)
        try press(36, "\r", in: host)
        #expect(await waitUntil { model.draft.allGuests.map(\.email) == ["rory@yale.invalid"] })
        try await host.settle()
        try type("so", in: host)
        try await host.settle()
        try press(53, "\u{1B}", in: host)
        try await host.settle()
        #expect(model.question == nil)
        #expect(
            host.views(NSTextField.self).contains {
                $0.isEditable && $0.stringValue.isEmpty && $0.placeholderString?.hasPrefix("Add a person") == true
            })
    }

    @Test("busy, free and not known are said in words, and a suggested time moves the event")
    func times() async throws {
        let fixture = try await AttendeeFixture()
        let model = try await fixture.new([
            .init(email: AttendeeFixture.sookie, name: "Sookie"), .init(email: AttendeeFixture.luke, name: "Luke"),
        ])
        try await fixture.busy(AttendeeFixture.me, [], for: model)
        try await fixture.busy(
            AttendeeFixture.sookie, [("2027-01-14 09:30", "2027-01-14 11:00", .busy)], for: model)
        try await fixture.busy(AttendeeFixture.luke, nil, for: model)
        let host = try await host(fixture, model, isFull: false)
        defer { host.close() }
        #expect(await waitUntil { isShown("Sookie is busy at this time.", in: host) })
        #expect(isShown("Times not known: Luke", in: host))
        try press("Thu 14 Jan", in: host)
        #expect(await waitUntil { model.time.start == (try? GridFixture().date("2027-01-14 11:00")) })
        #expect(await waitUntil { isShown("Everyone else is free at this time.", in: host) })
        #expect(!isShown("Sookie is busy", in: host))
    }

    @Test("dragging over the grid of Find a Time picks a time")
    func findTime() async throws {
        let fixture = try await AttendeeFixture()
        let model = try await fixture.new([.init(email: AttendeeFixture.sookie, name: "Sookie")])
        let text = fixture.text
        let now = model.services.now()
        let host = try ShellHost(
            try await ShellMirror.seed(calendars: false, messages: 1), size: FindTimeSheet.size, takesClicks: true
        ) { _ in AnyView(FindTimeSheet(model: model, text: text, now: now)) }
        defer { host.close() }
        try await host.settle(.milliseconds(600))
        #expect(isShown("Use This Time", in: host))
        // Over some empty hours in the middle of the week, wherever the grid has scrolled to.
        let from = NSPoint(x: 700, y: 330)
        let to = NSPoint(x: 700, y: 270)
        for (type, point) in [
            (NSEvent.EventType.leftMouseDown, from), (.leftMouseDragged, NSPoint(x: 700, y: 300)),
            (.leftMouseDragged, to), (.leftMouseUp, to),
        ] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: host.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .leftMouseUp ? 0 : 1))
            host.window.sendEvent(event)
            try await host.settle(.milliseconds(30))
        }
        let before = model.time
        try press("Use This Time", in: host)
        #expect(await waitUntil { model.time != before })
        #expect(model.time.duration >= 1_800)
    }
}
