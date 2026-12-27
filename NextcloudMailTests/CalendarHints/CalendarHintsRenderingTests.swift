// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NCMailFixtures
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI
import Testing

@testable import NextcloudMail

/// Pictures for a person to look at, so off unless asked for:
///
/// ```
/// TEST_RUNNER_NCM_CALENDAR_HINTS_RENDER=1 xcodebuild … test \
///   -only-testing:NextcloudMailTests/CalendarHintsRenderingTests
/// ```
///
/// The files go to `ncmail-calendar-hints` in the sandbox's temporary directory.
@Suite(
    "Calendar hints: rendering", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_CALENDAR_HINTS_RENDER"] != nil))
@MainActor
struct CalendarHintsRenderingTests {
    private let folder: URL
    private static let looks: [(String, ShellHost.Look)] = [
        ("", .init()), ("-dark", .init(appearance: .darkAqua)),
        ("-rtl", .init(isRightToLeft: true, locale: Locale(identifier: "ar"))),
    ]

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-calendar-hints")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func save(_ host: ShellHost, _ name: String) async throws {
        try await host.settle(.seconds(1))
        try #require(try host.image().representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    @Test func messageList() async throws {
        let mail = try await HintMirror()
        let long = try await mail.invite(
            day: 8, uid: "long", remoteId: 9_001, title: "Founders’ dinner with the whole family and their guests")
        let open = try await mail.invite(day: 5, uid: "open", remoteId: 9_004)
        let yes = try await mail.invite(day: 6, uid: "yes", remoteId: 9_002, title: "Book club")
        let no = try await mail.invite(day: 7, uid: "no", remoteId: 9_003, title: "Budget")
        try await mail.event(
            "A long talk about the price of flour and butter", ["DTSTART:\(HintMirror.day(8))T100000", "DURATION:PT1H"])
        for (uid, day, answer) in [("yes", 6, "ACCEPTED"), ("no", 7, "DECLINED")] {
            let ics = MailCalendarFixture.ics(
                method: nil, uid: uid, start: "\(HintMirror.day(day))T100000", end: "\(HintMirror.day(day))T113000",
                answer: answer, title: uid == "yes" ? "Book club" : "Budget"
            ).replacingOccurrences(of: ";TZID=Europe/Berlin", with: "")
            let write = try #require(
                CalendarObjectWrite(
                    calendar: try ICalendar.parse(ics), ics: ics, href: "\(uid).ics", etag: nil,
                    ownAddresses: [MailCalendarFixture.me]))
            try await mail.store.upsert(calendarObjects: [write], calendarId: mail.calendar)
        }
        let body = try await mail.store.body(messageId: yes)
        try await mail.store.upsert(
            body: MessageBodyWrite(
                fetchedAt: 1, plainBody: "The book is attached.", schedulingJSON: body?.body.schedulingJSON,
                attachments: ["chapter-one.pdf", "chapter-two.pdf"].map {
                    AttachmentWrite(attachmentId: $0, fileName: $0, mime: "application/pdf", size: 52_000)
                }), for: yes)
        for (suffix, look) in Self.looks {
            let host = try await mail.host(CGSize(width: 1_300, height: 820), look: look)
            defer { host.close() }
            let list = try #require(host.session.triage.listStore)
            #expect(await waitUntil { list.invitations.chips.count == 4 })
            #expect(await waitUntil { list.invitations.chip(long)?.clashes.isEmpty == false })
            #expect(list.invitations.chip(open)?.answer == .needed && list.invitations.chip(no)?.answer == .declined)
            list.selection = [yes]
            #expect(await waitUntil { Spoken.has("Attach to", in: host.window) })
            // A window that was never on a display lays its rows out again only when they scroll.
            let table = try host.messageTable()
            for row in [40, 0] {
                table.scrollRowToVisible(row)
                try await host.settle(.seconds(1))
            }
            try await save(host, "list\(suffix)")
        }
    }

    @Test func composer() async throws {
        let mail = try await HintMirror()
        try await mail.addUsers()
        try await mail.setAway("sookie", days: 5)
        try await mail.setAway("luke", days: 12)
        try await mail.event("Flour delivery", ["DTSTART:\(HintMirror.day(6))T100000", "DURATION:PT1H"])
        let date = (Calendar.current.date(byAdding: .day, value: 6, to: .now) ?? .now)
            .formatted(Date.FormatStyle(locale: Locale(identifier: "en_GB")).day().month(.wide).year())
        for (suffix, look) in Self.looks {
            let (host, model) = try await mail.composer(size: CGSize(width: 900, height: 780), look: look)
            defer { host.close() }
            model.add(
                [
                    ComposerAddress(email: "sookie@example.invalid", label: "Sookie St. James"),
                    ComposerAddress(email: "luke@example.invalid", label: "Luke Danes"),
                ], to: \.to)
            model.subject = "Coffee"
            let view = try #require(model.document.textView)
            view.insertText("Shall we meet on \(date) at 10:00?\n", replacementRange: view.selectedRange())
            try await host.settle(.seconds(2))
            try await save(host, "composer\(suffix)")
            let line = try #require(Spoken.labels(host.window).first { $0.contains("Flour delivery") })
            try Spoken.press(line, in: host.window)
            try await host.settle(.seconds(1))
            try await save(host, "composer-day\(suffix)")
        }
    }

    @Test func day() async throws {
        let f = try await MailCalendarFixture(now: "2027-01-14 08:10")
        try await f.hold(
            MailCalendarFixture.ics(method: nil, uid: "a", answer: "ACCEPTED", title: "Supplier meeting"), name: "a")
        let shell = try await f.shell()
        let now = try f.date("2027-01-14 08:10")
        let mirror = try await ShellMirror.seed(calendars: false, messages: 1)
        for (suffix, look) in Self.looks {
            let host = try ShellHost(mirror, size: CGSize(width: 280, height: 820), look: look) { session in
                let hints = ComposerHints()
                hints.connect(shell)
                if let start = try? f.date("2027-01-14 13:00"), let next = try? f.date("2027-01-15 09:00") {
                    hints.pick(DateInterval(start: start, duration: 5_400))
                    hints.pick(DateInterval(start: next, duration: 3_600))
                }
                let model = ComposerModel(
                    request: .new(accountId: nil, mailto: nil), session: ComposerServices(session: session))
                guard let focus = hints.focus else { return AnyView(EmptyView()) }
                return AnyView(ComposerDay(shell: shell, focus: focus, hints: hints, model: model, now: now))
            }
            defer { host.close() }
            try await save(host, "day\(suffix)")
        }
    }

    @Test func eventsInThePanel() async throws {
        let mail = try await HintMirror()
        try await mail.enableSieve()
        let vacation = try await mail.event(
            "Vacation in Maine",
            ["DTSTART;VALUE=DATE:\(HintMirror.day(10))", "DTEND;VALUE=DATE:\(HintMirror.day(17))"])
        let ics = String(decoding: try FixtureBytes.data("birthday-event-ws61.ics"), as: UTF8.self)
        let write = try #require(
            CalendarObjectWrite(
                calendar: try ICalendar.parse(ics), ics: ics, href: "birthday.ics", etag: nil, ownAddresses: []))
        let birthday = try #require(
            try await mail.store.upsert(calendarObjects: [write], calendarId: mail.calendar).first)
        let books = try await mail.store.syncAddressBooks(
            [AddressBookRecord(loginId: mail.loginId, url: "/books/lorelai/contacts/")], loginId: mail.loginId)
        let book = try #require(books.first?.id)
        try await mail.store.upsert(
            contact: ContactRecord(
                addressBookId: book, href: "card.vcf", uid: "ncmail-ws61-card", vcard: "",
                displayName: "Fixture Person", syncedAt: 1),
            emails: [ContactEmailRecord(contactId: 0, position: 0, email: "fixture-person@example.com")])
        for (suffix, look) in Self.looks {
            let host = try await mail.host(CGSize(width: 1_440, height: 860), look: look)
            defer { host.close() }
            let shell = host.session.calendar
            shell.setAgendaOpen(true)
            for (name, object) in [("vacation", vacation), ("birthday", birthday)] {
                shell.editor?.open(.existing(objectId: object, recurrenceID: try await mail.next(object)), at: .panel)
                #expect(await waitUntil { shell.eventEditor?.session?.model.opened?.record.id == object })
                try await save(host, "\(name)\(suffix)")
            }
        }
    }

    @Test func teamAndAutoresponder() async throws {
        let mail = try await HintMirror(login: "richard")
        try await mail.enableSieve()
        let (row, members) = try TeamsListingTests.rows(myLevel: 9)
        let team = try #require(try await mail.store.replaceTeams([row], loginId: mail.loginId).first)
        try await mail.store.replaceTeamMembers(members, teamId: try #require(team.id))
        try await mail.store.upsert(
            serverResult: ServerResultRecord(
                loginId: mail.loginId, kind: ServerResultKind.teams.rawValue, key: ServerResultKind.teamsKey,
                payloadJSON: #"{"status":"ready","data":{"count":1}}"#, fetchedAt: 1))
        let identity = mail.mirror.identities[0]
        let session = AccountSession.identifier(server: identity.serverURL, loginName: identity.loginName)
        let day = CivilDay(Date.now.addingTimeInterval(864_000), in: .current)
        for (suffix, look) in Self.looks {
            let host = try ShellHost(mail.mirror, size: CGSize(width: 900, height: 420), look: look) { app in
                AnyView(
                    HStack(alignment: .top) {
                        TeamDetailView(sessionId: session, teamId: "t1").frame(width: 420)
                        Form {
                            AwayEventOffer(
                                days: AwayDays(first: day, last: day), loginId: mail.loginId, shell: app.calendar
                            ) {}
                        }
                        .formStyle(.grouped)
                    })
            }
            defer { host.close() }
            host.session.calendar.editor = CalendarTasksTests.RecordingEditor()
            try await host.settle(.seconds(1))
            try await save(host, "team-and-away\(suffix)")
        }
    }
}
