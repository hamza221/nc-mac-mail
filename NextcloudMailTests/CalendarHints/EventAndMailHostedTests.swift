// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NCMailFixtures
import NCMailNet
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI
import Testing

@testable import NextcloudMail

/// From a message, a team, a birthday and an absence to the other app's part, through the buttons.
@Suite("Between events and mail: hosted", .serialized)
@MainActor
struct EventAndMailHostedTests {
    // MARK: Files of a message

    /// An editor whose uploads go nowhere, which is said with the name of the file.
    private func useEditorWithFiles(_ host: ShellHost, _ mail: HintMirror) throws {
        let shell = host.session.calendar
        let server = try #require(URL(string: mail.mirror.identities[0].serverURL))
        let credentials = BasicCredentials(loginName: "lorelai", appPassword: "not-a-password")
        let files = FilesListingSync(
            store: mail.store,
            dav: DAVClient(server: server, credentials: credentials, transport: ReplayTransport.offline),
            client: MailClient(
                server: server, credentials: credentials, transport: ReplayTransport.offline, clientVersion: "test"),
            loginId: mail.loginId)
        var services = EventEditorServices(
            store: mail.store, clock: shell.clock, logins: { [weak shell] in shell?.catalog.logins ?? [] },
            writer: { [queue = mail.queue] _ in queue.calendar })
        services.files = { _ in files }
        shell.editor = EventEditorCenter(shell: shell, services: services) { false }
    }

    private func attach(_ names: [String], to message: Int64, _ mail: HintMirror) async throws {
        try await mail.store.upsert(
            body: MessageBodyWrite(
                fetchedAt: 1, plainBody: "Here it is.",
                schedulingJSON: try await mail.store.body(messageId: message)?.body.schedulingJSON,
                attachments: names.enumerated().map {
                    AttachmentWrite(attachmentId: "\($0 + 1)", fileName: $1, mime: "application/pdf", size: 5)
                }), for: message)
        for index in names.indices {
            try await mail.store.storeInlineAttachment(
                messageId: message, attachmentId: "\(index + 1)", data: Data("bytes".utf8), fetchedAt: 1)
        }
    }

    @Test("a message about an event offers it for its files, and the editor opens on it with them")
    func files() async throws {
        let mail = try await HintMirror()
        let id = try await mail.invite(day: 6)
        let object = try await CalendarMirrorFixture.write(
            "tasting", ["SUMMARY:Menu tasting", "DTSTART:\(HintMirror.day(6))T100000", "DURATION:PT1H"],
            component: "VEVENT", others: [], to: mail.calendar, in: mail.store, own: [])
        try await attach(["menu.pdf"], to: id, mail)
        // Another message with a file, about nothing.
        let other = try await mail.message(9_001, subject: "Invoice")
        try await attach(["invoice.pdf"], to: other, mail)

        let host = try await mail.host()
        defer { host.close() }
        try useEditorWithFiles(host, mail)
        let shell = host.session.calendar
        let list = try #require(host.session.triage.listStore)
        list.selection = [other]
        #expect(await waitUntil { Spoken.has("invoice.pdf", in: host.window) })
        try await host.settle()
        #expect(!Spoken.has("Attach to", in: host.window))

        list.selection = [id]
        #expect(await waitUntil { Spoken.has("Attach to “Menu tasting”", in: host.window) })
        shell.setShowsCalendarInMail(false)
        #expect(await waitUntil { !Spoken.has("Attach to", in: host.window) })
        shell.setShowsCalendarInMail(true)
        #expect(await waitUntil { Spoken.has("Attach to “Menu tasting”", in: host.window) })

        try Spoken.press("Attach to “Menu tasting”", in: host.window)
        #expect(await waitUntil { shell.eventEditor?.session?.model.failure != nil })
        let model = try #require(shell.eventEditor?.session?.model)
        #expect(model.opened?.record.id == object && model.isEditing)
        #expect(model.failure == "“menu.pdf” could not be uploaded.")
        #expect(try await mail.store.pendingOperations(loginId: mail.loginId).isEmpty, "nothing is saved by itself")
    }

    @Test("an event made from a message is found by its link, and a read-only or cancelled one is not offered")
    func madeFromMessage() async throws {
        let mail = try await HintMirror()
        let message = try #require(try await mail.store.message(id: mail.mirror.messageIds[1]))
        let link = try #require(MessageDirectLink.url(messageIdHeader: message.messageId))
        let last = try #require(link.absoluteString.split(separator: "/").last.map(String.init))
        let shell = CalendarShell(store: mail.store)
        let identity = mail.mirror.identities[0]
        shell.catalog.watch([
            (AccountSession.identifier(server: identity.serverURL, loginName: identity.loginName), identity)
        ])
        #expect(await waitUntil { shell.catalog.hasCalendars })
        let files = MessageEventFiles()
        let following = Task {
            await files.follow(messageIds: [message.id], link: last, loginId: mail.loginId, shell: shell)
        }
        defer { following.cancel() }
        let kitchen = try #require(
            try await mail.store.calendars(loginId: mail.loginId).first { $0.displayName == "Kitchen" })
        var closed = kitchen
        closed.isWritable = false
        try await mail.store.upsert(calendar: closed)
        #expect(await waitUntil { shell.catalog.logins.flatMap(\.calendars).contains { !$0.isWritable } })
        following.cancel()
        let again = Task {
            await files.follow(messageIds: [message.id], link: last, loginId: mail.loginId, shell: shell)
        }
        defer { again.cancel() }
        let lines = ["DTSTART:\(HintMirror.day(4))T100000", "DURATION:PT1H", "URL:\(link.absoluteString)"]
        try await mail.event("Read only", lines, to: kitchen.id)
        try await mail.event("Off", lines + ["STATUS:CANCELLED"])
        try await Task.sleep(for: .milliseconds(300))
        #expect(files.target == nil)
        try await mail.event("Rota talk", lines)
        #expect(await waitUntil { files.target?.title == "Rota talk" })
    }

    // MARK: Teams

    @Test("a team's page schedules a meeting with the members whose address is known")
    func team() async throws {
        let mail = try await HintMirror(login: "emily")
        try await mail.addUsers()
        let (row, members) = try TeamsListingTests.rows(myLevel: 9)
        let team = try #require(try await mail.store.replaceTeams([row], loginId: mail.loginId).first)
        try await mail.store.replaceTeamMembers(members, teamId: try #require(team.id))
        try await mail.store.upsert(
            serverResult: ServerResultRecord(
                loginId: mail.loginId, kind: ServerResultKind.teams.rawValue, key: ServerResultKind.teamsKey,
                payloadJSON: #"{"status":"ready","data":{"count":1}}"#, fetchedAt: 1))
        let identity = mail.mirror.identities[0]
        let session = AccountSession.identifier(server: identity.serverURL, loginName: identity.loginName)
        let host = try ShellHost(mail.mirror, size: CGSize(width: 480, height: 600)) { _ in
            AnyView(TeamDetailView(sessionId: session, teamId: "t1"))
        }
        defer { host.close() }
        let editor = CalendarTasksTests.RecordingEditor()
        host.session.calendar.editor = editor
        #expect(await waitUntil { Spoken.has("Schedule Meeting", in: host.window) })
        try Spoken.press("Schedule Meeting", in: host.window)
        #expect(await waitUntil { editor.seed != nil })
        #expect(editor.seed?.title == team.displayName && editor.seed?.loginId == mail.loginId)
        #expect(editor.seed?.attendees.map(\.email).contains("user@example.com") == true)
        #expect(Spoken.has("left out", in: host.window))
        host.session.calendar.setShowsCalendarInMail(false)
        #expect(await waitUntil { !Spoken.has("Schedule Meeting", in: host.window) })
    }

    // MARK: Birthdays

    @Test("a birthday shows its contact and writes to them; another event does neither")
    func birthday() async throws {
        let mail = try await HintMirror()
        let ics = String(decoding: try FixtureBytes.data("birthday-event-ws61.ics"), as: UTF8.self)
        let write = try #require(
            CalendarObjectWrite(
                calendar: try ICalendar.parse(ics), ics: ics, href: "birthday.ics", etag: nil, ownAddresses: []))
        let object = try #require(
            try await mail.store.upsert(calendarObjects: [write], calendarId: mail.calendar).first)
        #expect(await BirthdayContact.find(object, loginId: mail.loginId, in: mail.store) == nil, "no card yet")
        let books = try await mail.store.syncAddressBooks(
            [AddressBookRecord(loginId: mail.loginId, url: "/books/lorelai/contacts/")], loginId: mail.loginId)
        let contact = try await mail.store.upsert(
            contact: ContactRecord(
                addressBookId: try #require(books.first?.id), href: "card.vcf", uid: "ncmail-ws61-card",
                vcard: String(decoding: try FixtureBytes.data("birthday-card-ws61.vcf"), as: UTF8.self),
                displayName: "Fixture Person", syncedAt: 1),
            emails: [ContactEmailRecord(contactId: 0, position: 0, email: "fixture-person@example.com")])
        let person = try #require(await BirthdayContact.find(object, loginId: mail.loginId, in: mail.store))
        #expect(person.contactId == contact.id && person.email == "fixture-person@example.com")
        #expect(person.accountId == mail.account.id)

        let host = try await mail.host()
        defer { host.close() }
        let shell = host.session.calendar
        shell.setAgendaOpen(true)
        var posted: [SystemLink] = []
        SystemEvents.shared.setHandler { posted.append($0) }
        shell.editor?.open(.existing(objectId: object, recurrenceID: try await mail.next(object)), at: .panel)
        #expect(await waitUntil { Spoken.has("Show Contact", in: host.window) })
        try Spoken.press("Show Contact", in: host.window)
        try Spoken.press("Write", in: host.window)
        #expect(await waitUntil { posted.count == 2 })
        guard case .contact(contact.id) = posted.first, case .composeFrom(mail.account.id, let mailto) = posted.last
        else {
            Issue.record("\(posted.count) links")
            return
        }
        #expect(mailto.absoluteString == "mailto:fixture-person@example.com")
        shell.setShowsCalendarInMail(false)
        #expect(await waitUntil { !Spoken.has("Show Contact", in: host.window) })
    }

    // MARK: Away

    @Test("an all-day vacation offers the autoresponder, whose form then has the days")
    func vacation() async throws {
        let mail = try await HintMirror()
        let object = try await mail.event(
            "Vacation in Maine",
            ["DTSTART;VALUE=DATE:\(HintMirror.day(10))", "DTEND;VALUE=DATE:\(HintMirror.day(17))"])
        let host = try await mail.host()
        defer { host.close() }
        let shell = host.session.calendar
        shell.setAgendaOpen(true)
        func open() async throws {
            shell.editor?.open(.existing(objectId: object, recurrenceID: try await mail.next(object)), at: .panel)
            #expect(await waitUntil { shell.eventEditor?.session?.model.draft.title == "Vacation in Maine" })
            try await host.settle()
        }
        try await open()
        #expect(!Spoken.has("Set Autoresponder", in: host.window), "the account has no Sieve")

        #expect(shell.eventEditor?.requestClose() == true)
        try await mail.enableSieve()
        try await open()
        #expect(await waitUntil { Spoken.has("Set Autoresponder\u{2026}", in: host.window) })
        // What opens Settings is the window's modifier; the request is what its form reads.
        try Spoken.press("Set Autoresponder\u{2026}", in: host.window)
        #expect(await waitUntil { SettingsTab.preferredTab == .accounts })
        SettingsTab.preferredTab = .general

        shell.setShowsCalendarInMail(false)
        #expect(await waitUntil { !Spoken.has("Set Autoresponder", in: host.window) })
    }

    @Test("Settings opens the form with the days of the event, and an autoresponder in place needs no offer")
    func form() async throws {
        let mail = try await HintMirror()
        try await mail.enableSieve()
        let days = try days(10, 16)
        let settings = SettingsStore(store: mail.store, sessions: [])
        settings.start()
        defer { settings.stop() }
        let host = try ShellHost(mail.mirror, size: CGSize(width: 900, height: 720)) { _ in
            AnyView(AccountsSettingsView().environment(settings))
        }
        defer { host.close() }
        let shell = host.session.calendar
        #expect(await waitUntil { shell.isInMail })
        #expect(await shell.accountsToAnswer(for: days, loginId: mail.loginId).map(\.id) == [mail.account.id])
        try await host.settle()
        #expect(host.views(NSDatePicker.self).isEmpty, "another page is open")
        shell.autoresponder = AutoresponderRequest(accountId: mail.account.id, days: days)
        let picked = { host.views(NSDatePicker.self).map { CivilDay($0.dateValue, in: .current) } }
        #expect(await waitUntil { picked() == [days.first, days.last] })
        #expect(shell.autoresponder == nil)

        try await mail.setAutoresponder(
            .init(
                enabled: true, start: OutOfOfficeDraft.isoString(days.first.start(in: .current)),
                end: OutOfOfficeDraft.isoString(shell.interval(of: days).end), subject: "Away", message: "Back soon"))
        #expect(await shell.accountsToAnswer(for: days, loginId: mail.loginId).isEmpty)
    }

    @Test("a saved absence offers an event, unless the calendar has one")
    func awayEvent() async throws {
        let mail = try await HintMirror()
        try await mail.enableSieve()
        try await mail.setAutoresponder(.init(enabled: false, subject: "Away", message: "Back soon"))
        var saved: [SettingsCommand] = []
        let services = AccountSettingsServices(
            queue: { _ in nil },
            run: { _, command in
                saved.append(command)
                return .success
            }, searchSharees: { _, _ in })
        let model = AccountSettingsModel(accountId: mail.account.id, store: mail.store, services: services)
        model.start()
        defer { model.stop() }
        let host = try ShellHost(mail.mirror, size: CGSize(width: 640, height: 720)) { _ in
            AnyView(AutoresponderHost(model: model))
        }
        defer { host.close() }
        let shell = host.session.calendar
        let editor = CalendarTasksTests.RecordingEditor()
        shell.editor = editor
        #expect(await waitUntil { shell.isInMail && Spoken.has("Save autoresponder", in: host.window) })

        let days = try days(10, 12)
        func save() async throws {
            shell.autoresponder = AutoresponderRequest(accountId: mail.account.id, days: days)
            #expect(await waitUntil { shell.autoresponder == nil })
            try await host.settle()
            let count = saved.count
            try Spoken.press("Save autoresponder", in: host.window)
            #expect(await waitUntil { saved.count == count + 1 && Spoken.has("Autoresponder saved", in: host.window) })
        }
        try await save()
        #expect(await waitUntil { Spoken.has("Add to Calendar\u{2026}", in: host.window) })
        try Spoken.press("Add to Calendar\u{2026}", in: host.window)
        #expect(await waitUntil { editor.seed != nil })
        let interval = shell.interval(of: days)
        #expect(editor.seed?.isAllDay == true && editor.seed?.start == interval.start)
        #expect(editor.seed?.end == interval.end && editor.seed?.title == "Out of office")
        #expect(await waitUntil { !Spoken.has("Add to Calendar", in: host.window) })

        try await mail.event(
            "Urlaub", ["DTSTART;VALUE=DATE:\(HintMirror.day(9))", "DTEND;VALUE=DATE:\(HintMirror.day(11))"])
        try await save()
        try await host.settle()
        #expect(!Spoken.has("Add to Calendar", in: host.window))
    }

    private func days(_ first: Int, _ last: Int) throws -> AwayDays {
        func day(_ offset: Int) throws -> CivilDay {
            CivilDay(try #require(Calendar.current.date(byAdding: .day, value: offset, to: .now)), in: .current)
        }
        return AwayDays(first: try day(first), last: try day(last))
    }
}

/// The section as the settings window shows it.
private struct AutoresponderHost: View {
    let model: AccountSettingsModel

    var body: some View {
        if let account = model.account {
            AutoresponderSection(model: model, account: account) { _ in }
        }
    }
}

extension HintMirror {
    func next(_ object: Int64) async throws -> ICalRecurrenceID {
        let row = try #require(try await store.calendarObject(id: object))
        return try #require(EventLocator.find(.next, in: row, now: .now, timeZone: .current)).recurrenceID
    }

    func enableSieve() async throws {
        _ = try await store.upsert(accounts: [
            AccountWrite(
                identity: mirror.identities[0], remoteId: account.remoteId, name: account.name,
                emailAddress: account.emailAddress, sieveEnabled: true)
        ])
        try await store.upsert(sieveState: SieveStateRecord(accountId: account.id, sieveEnabled: true, fetchedAt: 1))
    }

    func setAutoresponder(_ state: OutOfOfficeDraft.State) async throws {
        var json: [String: Any] = ["enabled": state.enabled]
        json["start"] = state.start
        json["end"] = state.end
        json["subject"] = state.subject
        json["message"] = state.message
        try await store.upsert(
            sieveState: SieveStateRecord(
                accountId: account.id, sieveEnabled: true,
                outOfOfficeJSON: String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self),
                fetchedAt: 2))
    }
}
