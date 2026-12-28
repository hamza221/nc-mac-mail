// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI
import Testing

@testable import NextcloudMail

/// The calendar in a composer, typed into and pressed as a user would.
@Suite("Calendar hints in the composer: hosted", .serialized)
@MainActor
struct ComposerHintsHostedTests {
    private static let sookie = ComposerAddress(email: "sookie@example.invalid", label: "Sookie St. James")
    private static let luke = ComposerAddress(email: "luke@example.invalid", label: "Luke")

    private func type(_ text: String, into model: ComposerModel) throws {
        let view = try #require(model.document.textView)
        view.insertText(text, replacementRange: view.selectedRange())
    }

    /// "on 1 January at 10:00", in words the date finder reads.
    private func day(_ offset: Int) -> String {
        let date = Calendar.current.date(byAdding: .day, value: offset, to: .now) ?? .now
        return date.formatted(
            Date.FormatStyle(locale: Locale(identifier: "en_GB")).day().month(.wide).year())
    }

    @Test("a time that is taken is said under the subject, stops nothing, and is gone with the switch")
    func clash() async throws {
        let mail = try await HintMirror()
        try await mail.event("Flour delivery", ["DTSTART:\(HintMirror.day(6))T100000", "DURATION:PT1H"])
        let (host, model) = try await mail.composer()
        defer { host.close() }
        model.add([Self.luke], to: \.to)
        model.subject = "Coffee"
        try type("Shall we meet on \(day(7)) at 10:00?", into: model)
        try await host.settle(.seconds(1.5))
        #expect(!Spoken.has("you have “", in: host.window), "\(Spoken.labels(host.window))")

        model.document.textView?.selectAll(nil)
        try type("Shall we meet on \(day(6)) at 10:00?", into: model)
        #expect(await waitUntil { Spoken.has("you have “Flour delivery” then", in: host.window) })
        #expect(model.warnings.isEmpty && model.canSend)

        host.session.calendar.setShowsCalendarInMail(false)
        #expect(await waitUntil { !Spoken.has("Flour delivery", in: host.window) })
    }

    @Test("writing about the event one was invited to is no clash with it")
    func ownEvent() async throws {
        let mail = try await HintMirror()
        let id = try await mail.invite(day: 6)
        try await CalendarMirrorFixture.write(
            "tasting", ["SUMMARY:Menu tasting", "DTSTART:\(HintMirror.day(6))T100000", "DURATION:PT1H"],
            component: "VEVENT", others: [], to: mail.calendar, in: mail.store, own: [])
        let (host, model) = try await mail.composer(.reply(messageId: id, mode: .sender))
        defer { host.close() }
        try type("Yes, on \(day(6)) at 10:00.", into: model)
        try await host.settle(.seconds(1.5))
        #expect(!Spoken.has("you have “", in: host.window))
    }

    @Test("only recipients known to be away have a line, with who takes over")
    func away() async throws {
        let mail = try await HintMirror()
        try await mail.addUsers()
        try await mail.setAway("sookie", days: 5)
        try await mail.setAway("luke", days: nil)
        let (host, model) = try await mail.composer()
        defer { host.close() }
        model.add([Self.sookie, Self.luke, ComposerAddress(email: "kirk@example.invalid")], to: \.to)
        #expect(await waitUntil { Spoken.has("Sookie St. James is away until", in: host.window) })
        #expect(Spoken.has("alice takes over.", in: host.window))
        #expect(Spoken.labels(host.window).filter { $0.contains("is away until") }.count == 1)

        // The answer arrives later than the recipient, or is over.
        try await mail.setAway("luke", days: 1)
        #expect(await waitUntil { Spoken.has("Luke is away until", in: host.window) })
        try await mail.setAway("sookie", days: -1)
        #expect(await waitUntil { !Spoken.has("Sookie St. James is away", in: host.window) })
        // The server also tells what is still to come. Today is the last day of another one.
        try await mail.setAway("luke", days: nil)
        #expect(await waitUntil { !Spoken.has("Luke is away", in: host.window) })
        try await mail.setAway("sookie", from: 2, days: 9)
        try await mail.setAway("luke", days: 0)
        #expect(await waitUntil { Spoken.has("Luke is away until", in: host.window) })
        #expect(!Spoken.has("Sookie St. James is away", in: host.window))
        host.session.calendar.setShowsCalendarInMail(false)
        #expect(await waitUntil { !Spoken.has("is away until", in: host.window) })
    }

    @Test("a server without absences says nothing about anybody, whatever an old answer said")
    func noAbsences() async throws {
        let mail = try await HintMirror()
        try await mail.addUsers(isAbsenceOn: false)
        try await mail.setAway("sookie", days: 5)
        let (host, model) = try await mail.composer()
        defer { host.close() }
        model.add([Self.sookie], to: \.to)
        try await host.settle(.seconds(1))
        #expect(!Spoken.has("is away until", in: host.window))
    }

    @Test("the day beside the message inserts the free times of the day it shows")
    func insertFreeTimes() async throws {
        let mail = try await HintMirror()
        let (host, model) = try await mail.composer()
        defer { host.close() }
        try Spoken.press("Show Agenda", in: host.window)
        #expect(await waitUntil { Spoken.has("Insert Free Times", in: host.window) })
        #expect(await waitUntil { Spoken.has("Next day", in: host.window) })
        // A fair takes the next days whole, and then every day has a stand-up at nine.
        for _ in 0..<4 {
            try Spoken.press("Next day", in: host.window)
            try await host.settle()
        }
        try Spoken.press("Insert Free Times", in: host.window)
        #expect(await waitUntil { !model.document.plainText().isEmpty })
        let text = model.document.plainText()
        #expect(text.contains("I am free at these times ("), "\(text)")
        #expect(text.contains("9:30 –") || text.contains("9:30–") || text.contains("9:30\u{2009}"), "\(text)")
        #expect(model.document.html().contains("<li>"))
        try Spoken.press("Close agenda", in: host.window)
        #expect(await waitUntil { !Spoken.has("Insert Free Times", in: host.window) })
        host.session.calendar.setShowsCalendarInMail(false)
        #expect(await waitUntil { !Spoken.has("Show Agenda", in: host.window) })
    }

    @Test("a drag in the day picks a time, dragging that moves it, and inserting it takes it away")
    func picking() async throws {
        let f = try await MailCalendarFixture(now: "2027-01-14 08:10")
        let ics = MailCalendarFixture.ics(method: nil, uid: "a", answer: "ACCEPTED", title: "Supplier meeting")
        try await f.hold(ics)
        let shell = try await f.shell()
        let now = try f.date("2027-01-14 08:10")
        let hints = ComposerHints()
        hints.connect(shell)
        let focus = try #require(hints.focus)
        focus.pick(shell.clock.today, time: DateInterval(start: try f.date("2027-01-14 10:00"), duration: 3_600))
        let mirror = try await ShellMirror.seed(calendars: false, messages: 1)
        let host = try ShellHost(mirror, size: CGSize(width: 280, height: 1_000), takesClicks: true) { session in
            let model = ComposerModel(
                request: .new(accountId: nil, mailto: nil), session: ComposerServices(session: session))
            return AnyView(ComposerDay(shell: shell, focus: focus, hints: hints, model: model, now: now))
        }
        defer { host.close() }
        try await host.settle(.seconds(1))
        func mouse(_ type: NSEvent.EventType, _ y: CGFloat) async throws {
            host.window.sendEvent(
                try #require(
                    NSEvent.mouseEvent(
                        with: type, location: NSPoint(x: 160, y: y), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)))
            try await host.settle(.milliseconds(20))
        }
        func drag(_ from: CGFloat, _ to: CGFloat) async throws {
            try await mouse(.leftMouseDown, from)
            for step in 1...4 { try await mouse(.leftMouseDragged, from + (to - from) * CGFloat(step) / 4) }
            try await mouse(.leftMouseUp, to)
        }
        let event = try #require(
            Spoken.elements(host.window).first { $0.label.hasPrefix("Supplier meeting") }?.element as AnyObject?)
        let frame = host.window.convertFromScreen(try #require(event.accessibilityFrame?()))
        try await host.click(NSPoint(x: frame.midX, y: frame.midY))
        #expect(await waitUntil { host.window.childWindows?.count == 1 }, "what the event is")
        host.window.childWindows?.forEach { $0.close() }
        try await drag(300, 180)
        #expect(await waitUntil { hints.picks.count == 1 })
        let first = try #require(hints.picks.first)
        #expect(first.duration >= 3_600 && first.duration.truncatingRemainder(dividingBy: 900) == 0)
        try await host.settle()
        try await drag(240, 300)
        #expect(await waitUntil { hints.picks.first.map { $0.start < first.start } == true })
        #expect(hints.picks.count == 1 && hints.picks.first?.duration == first.duration)
        #expect(try await f.store.pendingOperations(loginId: f.loginId).isEmpty, "nothing in the calendar moved")

        try Spoken.press("Insert 1 Time", in: host.window)
        #expect(await waitUntil { hints.picks.isEmpty })
    }

    @Test("in plain text the times keep their lines")
    func plainText() async throws {
        let mail = try await HintMirror()
        let (host, model) = try await mail.composer()
        defer { host.close() }
        model.document.disableFormatting()
        let when = host.session.calendar.when(Locale(identifier: "en_GB"))
        let start = Date.now
        model.insert(
            freeTimes: FreeTimesText(
                times: [
                    DateInterval(start: start, duration: 1_800), DateInterval(start: start + 86_400, duration: 1_800),
                ],
                when: when))
        #expect(model.document.plainText().split(separator: "\n").count == 3)
    }

    @Test("Send offers the hour before the next meeting with a recipient")
    func sendAroundMeeting() async throws {
        let mail = try await HintMirror()
        try await mail.event(
            "Budget",
            [
                "DTSTART:\(HintMirror.day(3))T150000", "DURATION:PT1H", "ORGANIZER:mailto:lorelai@example.invalid",
                "ATTENDEE;CN=Luke;PARTSTAT=ACCEPTED:mailto:luke@example.invalid",
            ])
        let quiet = try await sendMenu(mail, isInMail: false)
        #expect(!quiet.1.titles.contains { $0.contains("your meeting") }, "\(quiet.1.titles)")
        quiet.0.close()
        let (host, menu, model) = try await sendMenu(mail, isInMail: true)
        defer { host.close() }
        #expect(menu.titles.contains { $0.hasPrefix("After your meeting with Luke") })
        try menu.choose("Before your meeting with Luke")
        let day = try #require(Calendar.current.date(byAdding: .day, value: 3, to: .now))
        let start = try #require(Calendar.current.date(bySettingHour: 14, minute: 0, second: 0, of: day))
        #expect(await waitUntil { model.sendAt == start })
    }

    private func sendMenu(_ mail: HintMirror, isInMail: Bool) async throws -> (ShellHost, NSMenu, ComposerModel) {
        let (host, model) = try await mail.composer()
        host.session.calendar.setShowsCalendarInMail(isInMail)
        model.add([Self.luke], to: \.to)
        model.subject = "Coffee"
        try await host.settle(.seconds(1.5))
        return (host, try host.menu(with: "Send now"), model)
    }

    @Test("a booking link goes into the text, and a proposal opens with the recipients")
    func booking() async throws {
        let mail = try await HintMirror()
        try await mail.addUsers()
        let config = try BookingFixture.recordedConfig()
        try await mail.store.upsert(
            serverResult: ServerResultRecord(
                loginId: mail.loginId, kind: BookingList.appointments.kind, key: BookingList.key,
                payloadJSON:
                    #"{"status":"ready","data":\#(String(decoding: try JSONEncoder().encode([config]), as: UTF8.self))}"#,
                fetchedAt: 0))
        var center: BookingCenter?
        var asked: [BookingList] = []
        let (host, model) = try await mail.composer { session in
            var services = BookingServices(shell: session.calendar)
            services.refresh = { _, list in
                asked.append(list)
                return true
            }
            let made = BookingCenter(services: services) { [shell = session.calendar] in $0 === shell.view }
            session.calendar.booking = made
            center = made
        }
        defer { host.close() }
        let booking = try #require(center)
        #expect(await waitUntil { !booking.links(loginId: mail.loginId).isEmpty && asked == [.appointments] })
        model.add([Self.luke], to: \.to)
        try await host.settle(.seconds(1))
        let menu = try host.menu(with: "Insert Booking Link")
        let item = try menu.item(titled: "Insert Booking Link")
        let links = try #require(item.submenu)
        ShellHost.open(links)
        try await host.settle()
        let link = try #require(booking.links(loginId: mail.loginId).first)
        try links.choose(link.name)
        #expect(await waitUntil { model.document.plainText().contains(link.name) })
        #expect(model.document.html().contains(link.url.absoluteString))

        #expect(menu.titles.contains("Propose Meeting Times\u{2026}"), "\(menu.titles)")
        try menu.choose("Propose Meeting Times")
        #expect(await waitUntil { booking.session != nil })

        host.session.calendar.setShowsCalendarInMail(false)
        try await host.settle()
        let quiet = try host.menu(with: "Smart picker").titles
        #expect(!quiet.contains { $0.contains("Booking") || $0.contains("Propose") }, "\(quiet)")
    }
}
