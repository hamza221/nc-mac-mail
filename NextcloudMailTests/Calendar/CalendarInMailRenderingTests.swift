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

/// Pictures for a person to look at, so off unless asked for:
///
/// ```
/// TEST_RUNNER_NCM_MAIL_CALENDAR_RENDER=1 xcodebuild … test \
///   -only-testing:NextcloudMailTests/CalendarInMailRenderingTests
/// ```
///
/// The files go to `ncmail-calendar-in-mail` in the sandbox's temporary directory.
@Suite(
    "Calendar in mail: rendering", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_MAIL_CALENDAR_RENDER"] != nil))
@MainActor
struct CalendarInMailRenderingTests {
    private typealias Fixture = MailCalendarFixture

    private let folder: URL
    private static let looks: [(String, ShellHost.Look)] = [
        ("", .init()), ("-dark", .init(appearance: .darkAqua)),
        ("-rtl", .init(isRightToLeft: true, locale: Locale(identifier: "ar"))),
    ]
    private static let weekly = "RRULE:FREQ=WEEKLY;COUNT=20"

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-calendar-in-mail")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func save(_ host: ShellHost, _ name: String, window: NSWindow? = nil) async throws {
        try await host.settle(.seconds(1))
        try #require(try host.image(of: window).representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    /// Views of the fixture's fixed clock, in a window of their own.
    private func save(
        _ name: String, _ size: CGSize, _ mirror: ShellMirror, @ViewBuilder _ content: @escaping () -> some View
    ) async throws {
        for (suffix, look) in Self.looks {
            let host = try ShellHost(mirror, size: size, look: look, takesClicks: true) { _ in
                AnyView(
                    content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(.background))
            }
            defer { host.close() }
            try await save(host, "\(name)\(suffix)")
        }
    }

    // MARK: - The card

    private struct Situation {
        let shell: CalendarShell
        let cards: Fixture.Cards
    }

    /// - Parameters:
    ///   - held: what the calendar has.
    ///   - earlier: what an earlier message about the event said.
    private func situation(
        _ ics: String, held: [String] = [], earlier: String? = nil, now: String = "2027-01-05 09:00",
        prepare: (Fixture, Int64) async throws -> Void = { _, _ in }
    ) async throws -> Situation {
        let f = try await Fixture()
        for (index, held) in held.enumerated() { try await f.hold(held, name: "held-\(index)") }
        if let earlier { try await f.message(1, ics: earlier, sentAt: "2027-01-04 08:00") }
        let message = try await f.message(2, ics: ics)
        try await prepare(f, message)
        let shell = try await f.shell()
        let cards = try await f.cards(for: message, now: now)
        #expect(await waitUntil { cards.reading != nil && !cards.model.eventCalendars.isEmpty })
        // The other messages and the calendar's copy arrive one after the other.
        try await Task.sleep(for: .milliseconds(200))
        let query = CalendarBusyQuery(
            times: cards.model.busyTimes, uid: cards.model.busyUID, logins: shell.catalog.logins,
            timeZone: shell.clock.timeZone)
        if query.interval != nil {
            let busy = Task { await shell.followBusy(query) { cards.model.set(clashes: $0) } }
            #expect(await waitUntil { cards.model.clashes != nil })
            busy.cancel()
        }
        return Situation(shell: shell, cards: cards)
    }

    private static func supplier(_ start: String = "20270114T103000", _ end: String = "20270114T113000") -> String {
        Fixture.ics(method: nil, uid: "supplier", start: start, end: end, answer: "ACCEPTED", title: "Supplier meeting")
    }

    private func situations() async throws -> [Situation] {
        let place = ["LOCATION:Kitchen", "DESCRIPTION:Bring an appetite. There will be seven courses."]
        let moved = Fixture.ics(
            start: "20270115T150000", end: "20270115T160000", sequence: 1, title: "Menu tasting",
            extra: ["LOCATION:Library"])
        let series = Fixture.ics(extra: [Self.weekly] + place)
        let declinedOnce = Fixture.ics(
            method: nil, answer: "ACCEPTED", extra: [Self.weekly] + place,
            parts: [
                [
                    "SUMMARY:Menu tasting", "RECURRENCE-ID;TZID=Europe/Berlin:20270121T100000",
                    "DTSTART;TZID=Europe/Berlin:20270121T100000", "DTEND;TZID=Europe/Berlin:20270121T110000",
                    "ORGANIZER:mailto:\(Fixture.sookie)", "ATTENDEE;PARTSTAT=DECLINED:mailto:\(Fixture.me)",
                ]
            ])
        let reply = Fixture.ics(method: "REPLY", answer: "ACCEPTED").replacingOccurrences(
            of: "ATTENDEE;CN=Luke;PARTSTAT=NEEDS-ACTION:mailto:luke@example.invalid\r\n", with: "")
        let stranger = Fixture.ics().replacingOccurrences(of: Fixture.me, with: "michel@example.invalid")
        func held(_ answer: String) -> String { Fixture.ics(method: nil, answer: answer, extra: place) }

        return [
            try await situation(Fixture.ics(extra: place), held: [Self.supplier()]),
            try await situation(Fixture.ics(extra: place)),
            try await situation(series, held: [Self.supplier("20270121T100000", "20270121T110000")]),
            try await situation(Fixture.ics(), held: [held("ACCEPTED")]),
            try await situation(Fixture.ics(), held: [held("TENTATIVE"), Self.supplier()]),
            try await situation(Fixture.ics(), held: [held("DECLINED")]),
            try await situation(series, held: [declinedOnce]),
            try await situation(moved, held: [], earlier: Fixture.ics(extra: place)),
            try await situation(
                Fixture.ics(extra: place), held: [moved.replacingOccurrences(of: "METHOD:REQUEST\r\n", with: "")]),
            try await situation(Fixture.ics(method: "CANCEL", sequence: 1, extra: place), held: [held("ACCEPTED")]),
            try await situation(Fixture.ics(extra: place), now: "2027-02-05 09:00"),
            try await situation(stranger),
            try await situation(reply),
            try await situation(Fixture.ics(extra: place), held: [held("NEEDS-ACTION")]) { f, _ in
                let object = try #require(try await f.store.calendarObjects(uid: "tasting", loginId: f.loginId).first)
                try await f.queue.calendar.answer(object, as: .accepted, addresses: [Fixture.me])
                try await CalendarConflictsTests.park(f.store, login: f.loginId, reason: .refused, server: nil)
            },
        ]
    }

    @Test func cards() async throws {
        let mirror = try await ShellMirror.seed(calendars: false, messages: 1)
        let all = try await situations()
        for (page, part) in [all.prefix(7), all.dropFirst(7)].enumerated() {
            try await save("cards-\(page + 1)", CGSize(width: 620, height: 1_500), mirror) {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(Array(part.enumerated()), id: \.offset) { _, situation in
                        ForEach(situation.cards.model.invitations) { invitation in
                            InvitationCard(invitation: invitation, model: situation.cards.model, shell: situation.shell)
                        }
                    }
                }
                .padding()
            }
        }
    }

    // MARK: - The chip and the panel

    @Test func dateChip() async throws {
        let f = try await Fixture()
        let shell = try await f.shell()
        shell.editor = CalendarTasksTests.RecordingEditor()
        let timed = FoundDate(start: try f.date("2027-01-14 10:00"), end: nil, hasTime: true)
        let day = FoundDate(start: try f.date("2027-01-14"), end: try f.date("2027-01-15"), hasTime: false)
        let days = FoundDate(start: try f.date("2027-01-14"), end: try f.date("2027-01-17"), hasTime: false)
        let supplier = CalendarClash(title: "Supplier meeting", start: timed.start, end: timed.interval.end)
        let long = CalendarClash(
            title: "The meeting about the meeting that we could not have last week", start: timed.start,
            end: timed.interval.end)
        let mirror = try await ShellMirror.seed(calendars: false, messages: 1)
        try await save("chip", CGSize(width: 480, height: 220), mirror) {
            VStack(alignment: .leading) {
                MessageDateChip(date: timed, clashes: [], messageId: 1, shell: shell)
                MessageDateChip(date: timed, clashes: [supplier], messageId: 1, shell: shell)
                MessageDateChip(date: timed, clashes: [long, supplier, supplier], messageId: 1, shell: shell)
                MessageDateChip(date: day, clashes: [], messageId: 1, shell: shell)
                MessageDateChip(date: days, clashes: [supplier, long], messageId: 1, shell: shell)
            }
            .padding()
        }
    }

    @Test func waitingInvitations() async throws {
        let mirror = try await ShellMirror.seed(calendars: false, messages: 1)
        for count in [1, 4] {
            let f = try await Fixture(logins: count == 1 ? ["lorelai"] : ["lorelai", "rory"])
            let now = try f.date("2027-01-05 09:00")
            try await f.hold(Self.supplier(), name: "supplier")
            for (index, title) in [
                "Menu tasting", "Founders’ dinner with the whole family and their guests", "Seminar", "Book club",
            ].prefix(count).enumerated() {
                try await f.hold(
                    Fixture.ics(
                        method: nil, uid: "waiting-\(index)", start: "202701\(14 + index)T100000",
                        end: "202701\(14 + index)T110000", title: title, extra: index == 1 ? [Self.weekly] : []),
                    name: "waiting-\(index)")
            }
            let shell = try await f.shell()
            shell.focus.pick(CivilDay(year: 2027, month: 1, day: 14))
            try await save("waiting-\(count)", CGSize(width: 300, height: 860), mirror) {
                AgendaPanel(shell: shell, now: now) { WaitingInvitations(shell: shell, now: now) }
            }
        }
    }

    // MARK: - The whole window

    /// Two messages about tomorrow's tasting, on top of the list.
    private func addThread(_ mirror: ShellMirror) async throws -> Int64 {
        let store = mirror.store
        let account = try #require(try await store.accounts().first)
        let login = try #require(try await store.logins().first?.id)
        let calendar = try #require(try await store.calendars(loginId: login).first?.id)
        let now = Int64(Date.now.timeIntervalSince1970)
        let tomorrow = CivilDay(Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now, in: .current)
        let day = String(format: "%04d%02d%02d", tomorrow.year, tomorrow.month, tomorrow.day)
        let ics = Fixture.ics(start: "\(day)T100000", end: "\(day)T113000", extra: ["LOCATION:Kitchen"])
        let lines = ics.components(separatedBy: "\r\n")
        let event = lines.drop { $0 != "BEGIN:VEVENT" }.dropFirst().prefix { $0 != "END:VEVENT" }
        try await CalendarMirrorFixture.write(
            "tasting", event.filter { !$0.hasPrefix("UID:") && !$0.hasPrefix("DTSTAMP:") }, component: "VEVENT",
            others: [], to: calendar, in: store, own: [Fixture.me])
        let ids = try await store.upsert(
            envelopes: ["Menu tasting", "Re: Menu tasting"].enumerated().map { index, subject in
                EnvelopeWrite(
                    remoteId: 9_000 + Int64(index), mailboxId: mirror.inboxId, accountId: account.id,
                    sentAt: now + Int64(index), syncedAt: now, messageId: "<tasting-\(index)@example.invalid>",
                    threadRootId: "<tasting@example.invalid>", subject: subject,
                    previewText: "Shall we try the new menu?", fromEmail: Fixture.sookie, fromLabel: "Sookie St. James",
                    addresses: [EnvelopeAddress(kind: .from, email: Fixture.sookie, label: "Sookie St. James")])
            })
        for id in ids {
            try await store.upsert(
                body: MessageBodyWrite(
                    fetchedAt: now, plainBody: "Shall we try the new menu?\n\nSookie",
                    schedulingJSON: try CalendarInvitationTests.scheduling(method: "REQUEST", ics)), for: id)
        }
        return try #require(try await store.calendarObjects(uid: "tasting", loginId: login).first?.id)
    }

    @Test func threadAndEvent() async throws {
        for (suffix, look) in Self.looks {
            let mirror = try await ShellMirror.seed()
            let object = try await addThread(mirror)
            let host = try ShellHost(mirror, size: CGSize(width: 1_440, height: 860), look: look)
            defer { host.close() }
            let shell = host.session.calendar
            host.session.navigation.select(.mailbox(mirror.inboxId))
            #expect(await waitUntil { ((try? host.messageTable().numberOfRows) ?? 0) >= 60 })
            #expect(await waitUntil { shell.catalog.hasCalendars })
            try host.messageTable().selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            shell.setAgendaOpen(true)
            try await host.settle(.seconds(3))
            try await save(host, "thread\(suffix)")

            let start = try #require(try await mirror.store.calendarObject(id: object)?.firstStart)
            let slot =
                Date(timeIntervalSince1970: TimeInterval(start))
                .formatted(
                    .iso8601.year().month().day().dateSeparator(.omitted).time(includingFractionalSeconds: false)
                        .timeSeparator(.omitted)) + "Z"
            shell.editor?.open(
                .existing(objectId: object, recurrenceID: ICalRecurrenceID(rawValue: slot)), at: .panel)
            #expect(await waitUntil { shell.eventEditor?.session != nil })
            try await save(host, "event-in-panel\(suffix)")
        }
    }

    @Test func contactCard() async throws {
        let mirror = try await ShellMirror.seed()
        _ = try await addThread(mirror)
        let login = try #require(try await mirror.store.logins().first?.id)
        let calendar = try #require(try await mirror.store.calendars(loginId: login).first?.id)
        try await CalendarMirrorFixture.write(
            "past",
            [
                "SUMMARY:Flour delivery and the long talk about it", "DTSTART:20260601T100000Z", "DURATION:PT1H",
                "ORGANIZER:mailto:\(Fixture.sookie)", "ATTENDEE;PARTSTAT=ACCEPTED:mailto:\(Fixture.me)",
            ], component: "VEVENT", others: [], to: calendar, in: mirror.store, own: [Fixture.me])
        for (suffix, look) in Self.looks {
            let host = try ShellHost(mirror, size: CGSize(width: 320, height: 320), look: look, takesClicks: true) {
                _ in
                AnyView(ContactCardPopover(email: Fixture.sookie, label: "Sookie St. James").background(.background))
            }
            defer { host.close() }
            #expect(await waitUntil { host.session.calendar.catalog.hasCalendars })
            try await save(host, "contact\(suffix)")
        }
    }
}
