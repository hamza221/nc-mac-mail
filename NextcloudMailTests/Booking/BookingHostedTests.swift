// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailStore
import NCMailSync
import SwiftUI
import Testing

@testable import NextcloudMail

/// The sheets in a window that is on no display: keys and the pointer in, commands out.
@Suite("Booking: hosted", .serialized)
@MainActor
struct BookingHostedTests {
    /// - Parameter content: what fills the window. A sheet of its own is a window AppKit gives no
    ///   gestures, so what the pointer is for is put into the window itself.
    private func host<Content: View>(
        _ size: CGSize, @ViewBuilder _ content: @escaping () -> Content
    ) async throws
        -> ShellHost
    {
        let host = try ShellHost(
            try await ShellMirror.seed(calendars: false, messages: 1), size: size, takesClicks: true
        ) { _ in AnyView(content().frame(width: size.width, height: size.height).background(.background)) }
        try await host.settle(.milliseconds(600))
        return host
    }

    private func fields(_ window: NSWindow) -> [NSTextField] {
        func all(_ view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(all)
        }
        return window.contentView.map(all)?.filter(\.isEditable) ?? []
    }

    private func peopleField(_ host: ShellHost) throws -> NSTextField {
        try #require(fields(host.window).first { $0.placeholderString?.hasPrefix("Add a person") == true })
    }

    /// Return in the people field.
    ///
    /// The form puts the focus on its title when it appears, on a busy machine after the first letters here.
    private func accept(in host: ShellHost) throws {
        let field = try peopleField(host)
        // Asking for what it has already would end the editing first.
        if field.currentEditor() == nil { #expect(host.window.makeFirstResponder(field)) }
        try host.key(36, "\r")
    }

    private func type(_ text: String, into field: NSTextField, _ window: NSWindow) throws {
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    private func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    @Test("a name typed into the sheet and ⌘Return make a schedule")
    func appointment() async throws {
        let fixture = try await BookingFixture()
        let host = try await host(CGSize(width: 900, height: 800)) {
            Color.clear.modifier(BookingSheet(shell: fixture.shell, view: fixture.shell.view))
        }
        defer { host.close() }
        let form = try await fixture.appointment()
        #expect(await waitUntil { host.window.attachedSheet != nil })
        let sheet = try #require(host.window.attachedSheet)
        try await host.settle(.milliseconds(500))
        let save = try key(36, "\r", .command)
        // Without a name there is nothing to save.
        _ = sheet.performKeyEquivalent(with: save)
        #expect(fixture.commands.isEmpty)
        let name = try #require(fields(sheet).first { $0.placeholderString == "What others can book" })
        try type("Tasting", into: name, sheet)
        #expect(await waitUntil { form.draft.name == "Tasting" })
        let maximum = try #require(fields(sheet).first { $0.placeholderString == "No limit" })
        try type("3", into: maximum, sheet)
        #expect(await waitUntil { form.canSave && form.draft.dailyMaximum == "3" })
        try await host.settle()
        #expect(sheet.performKeyEquivalent(with: save))
        #expect(await waitUntil { form.isSaved })
        guard case .createAppointment(let sent)? = fixture.commands.first else { throw BookingFixture.Missing() }
        #expect(sent.name == "Tasting" && sent.dailyMax == 3 && fixture.commands.count == 1)
        // Escape is Done now, and takes the sheet away.
        #expect(fixture.center.requestClose())
        #expect(await waitUntil { host.window.attachedSheet == nil })
    }

    @Test("Escape on a changed form asks, and Escape again goes on")
    func escape() async throws {
        let fixture = try await BookingFixture()
        let form = try await fixture.appointment()
        let host = try await host(AppointmentFormView.size) {
            AppointmentFormView(center: fixture.center, model: form)
        }
        defer { host.close() }
        form.draft.name = "Tasting"
        try await host.settle()
        #expect(host.window.performKeyEquivalent(with: try key(53, "\u{1b}")))
        #expect(await waitUntil { form.question == .discard })
        try await host.settle()
        #expect(host.window.performKeyEquivalent(with: try key(53, "\u{1b}")))
        #expect(await waitUntil { form.question == nil })
        #expect(fixture.center.session != nil && form.draft.name == "Tasting")
    }

    @Test("a drag in the calendar proposes a time, and dragging that moves it")
    func times() async throws {
        let fixture = try await BookingFixture()
        let form = try await fixture.proposal()
        // Tall enough to take it by its middle, where an end is not what is dragged.
        form.minutes = "120"
        let host = try await host(ProposalSheet.formSize) { ProposalSheet(center: fixture.center, model: form) }
        defer { host.close() }
        // Friday and Saturday of the week that is shown, in the right two thirds of the sheet.
        let grid: CGFloat = 341
        let column = (ProposalSheet.formSize.width - grid - CalendarGridMetrics.hourGutter) / 7
        func point(_ day: Int, _ y: CGFloat) -> NSPoint {
            NSPoint(x: grid + CalendarGridMetrics.hourGutter + (CGFloat(day) + 0.5) * column, y: y)
        }
        func drag(_ from: NSPoint, _ to: NSPoint) async throws {
            for (index, kind) in [
                NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseDragged, .leftMouseUp,
            ].enumerated() {
                let part = min(CGFloat(index) / 3, 1)
                let at = NSPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part)
                host.window.sendEvent(
                    try #require(
                        NSEvent.mouseEvent(
                            with: kind, location: at, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.window.windowNumber,
                            context: nil, eventNumber: 0, clickCount: 1, pressure: kind == .leftMouseUp ? 0 : 1)))
                try await host.settle(.milliseconds(20))
            }
        }
        // On a busy machine the first drag can come before the grid is there.
        for _ in 0..<4 where form.draft.dates.isEmpty {
            try await drag(point(4, 330), point(4, 280))
            _ = await waitUntil({ !form.draft.dates.isEmpty }, limit: .seconds(2))
        }
        let first = try #require(form.draft.dates.first?.date)
        let calendar = fixture.shell.clock.calendar
        #expect(calendar.dateComponents([.month, .day], from: first) == DateComponents(month: 1, day: 15))
        #expect(form.draft.dates.count == 1)

        try await host.settle()
        try await drag(point(4, 300), point(5, 300))
        #expect(await waitUntil { form.draft.dates.first?.date != first })
        let moved = try #require(form.draft.dates.first?.date)
        #expect(form.draft.dates.count == 1 && moved == calendar.date(byAdding: .day, value: 1, to: first))
    }

    @Test("an address typed into the people field and Return add that person")
    func people() async throws {
        let fixture = try await BookingFixture()
        let form = try await fixture.proposal()
        let host = try await host(ProposalSheet.formSize) { ProposalSheet(center: fixture.center, model: form) }
        defer { host.close() }
        let field = try peopleField(host)
        try type("Sookie <sookie@example.invalid>", into: field, host.window)
        try await host.settle()
        try accept(in: host)
        #expect(await waitUntil { form.draft.participants.count == 1 })
        #expect(form.draft.participants.first?.address == "sookie@example.invalid")
        #expect(form.draft.participants.first?.name == "Sookie")
    }

    @Test("a user of the server is found by name, and the form says in words when they are busy")
    func busyTimes() async throws {
        let fixture = try await BookingFixture()
        let form = try await fixture.proposal()
        try await fixture.answer(
            .principalSearch, "so", [FoundPrincipal(userId: "sol", name: "Sol", email: "sol@example.invalid")])
        await form.add([
            .init(email: "luke@example.invalid", name: "Luke"), .init(email: "michel@example.invalid", name: "Michel"),
        ])
        form.addTime(try fixture.date("2027-01-15 10:00"))
        try await fixture.busy("luke@example.invalid", [], for: form)
        try await fixture.busy("michel@example.invalid", nil, for: form)
        let host = try await host(ProposalSheet.formSize) { ProposalSheet(center: fixture.center, model: form) }
        defer { host.close() }
        #expect(await waitUntil { host.says("Everyone else is free at this time.") })
        #expect(host.says("Times not known: Michel") && host.says("Free on the days shown"))
        #expect(host.says("Michel: Times not known"))

        let field = try peopleField(host)
        try type("so", into: field, host.window)
        #expect(await waitUntil { host.says("sol@example.invalid") })
        try await host.settle()
        try accept(in: host)
        #expect(await waitUntil { form.draft.participants.map(\.name) == ["Luke", "Michel", "Sol"] })
        #expect(await waitUntil { host.says("Asking when everybody is free…") })
        #expect(!host.says("Everyone else is free"))
        try await fixture.busy(
            "sol@example.invalid", [("2027-01-15 09:00", "2027-01-15 10:15", .busy)], for: form)
        #expect(await waitUntil { host.says("Sol is busy at this time.") })
        #expect(host.says("Sol, busy") && host.says("Busy at times") && !host.says("Everyone else is free"))
    }

    @Test(
        "the New button is in the toolbar where the server has something to make, and the sidebar asks for both lists")
    func toolbar() async throws {
        for apps in [["calendar"], ["mail"]] {
            let mirror = try await ShellMirror.seed()
            let host = try ShellHost(mirror)
            defer { host.close() }
            let shell = host.session.calendar
            var refreshed: Set<BookingList> = []
            var services = BookingServices(shell: shell)
            services.refresh = { _, list in
                refreshed.insert(list)
                return true
            }
            shell.booking = BookingCenter(services: services) { $0 === shell.view }
            let login = try #require(try await mirror.store.logins().first?.id)
            try await mirror.store.save(
                serverSnapshot: ServerSnapshotRecord(
                    loginId: login, serverVersion: "36.0.0", apps: apps, checkedAt: 0))
            #expect(await waitUntil { shell.catalog.hasCalendars })
            #expect(!host.visibleToolbarItems.contains("calendar.new"))
            host.session.navigation.setShowingCalendar(true)
            if apps == ["calendar"] {
                #expect(await waitUntil { host.visibleToolbarItems.contains("calendar.new") })
                #expect(await waitUntil { refreshed == [.appointments, .proposals] })
            } else {
                try await host.settle(.seconds(1))
                #expect(host.visibleToolbarItems.contains("calendar.today"))
                #expect(!host.visibleToolbarItems.contains("calendar.new") && refreshed.isEmpty)
            }
        }
    }
}
