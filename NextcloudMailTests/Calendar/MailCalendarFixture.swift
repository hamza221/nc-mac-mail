// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import NextcloudUI
import Testing

@testable import NextcloudMail

/// Lorelai's mail and calendars around Thursday 14 January 2027, with a queue and nothing that sends
/// it: offline.
@MainActor
struct MailCalendarFixture {
    static let me = CalendarMirrorFixture.ownAddress
    static let sookie = "sookie@example.invalid"

    let mirror: CalendarMirrorFixture
    let personal: Int64
    let queue: MutationQueue
    let accounts: [AccountRecord]
    private let inboxes: [Int64]

    var store: MailStore { mirror.store }
    var loginId: Int64 { mirror.logins[0].id }

    init(logins: [String] = ["lorelai"], now: String = "2027-01-05 09:00") async throws {
        mirror = try await CalendarMirrorFixture(logins: logins, now: now)
        personal = try await mirror.calendar("Personal") { $0.isDefaultSchedule = true }
        queue = MutationQueue(store: mirror.store)
        var accounts: [AccountRecord] = []
        var inboxes: [Int64] = []
        for (index, login) in mirror.logins.enumerated() {
            let account = try #require(
                try await mirror.store.upsert(accounts: [
                    AccountWrite(
                        identity: login.identity, remoteId: 1, name: login.identity.loginName,
                        emailAddress: "\(login.identity.loginName)@mail.example.invalid")
                ]).first)
            let inbox = try #require(
                try await mirror.store.upsert(
                    mailboxes: [
                        MailboxWrite(
                            accountId: account.id, remoteId: Int64(index * 10 + 1), name: "INBOX",
                            displayName: "Inbox", specialRole: "inbox")
                    ], accountId: account.id
                ).first)
            accounts.append(account)
            inboxes.append(inbox.id)
        }
        self.accounts = accounts
        self.inboxes = inboxes
    }

    func date(_ text: String) throws -> Date { try GridFixture().date(text) }

    // MARK: iCalendar

    /// Sookie invites Lorelai and Luke. Times are on the clock of Berlin.
    static func ics(
        method: String? = "REQUEST", uid: String = "tasting", start: String = "20270114T100000",
        end: String = "20270114T110000", sequence: Int = 0, answer: String = "NEEDS-ACTION", title: String = "Menu tasting",
        extra: [String] = [], parts: [[String]] = []
    ) -> String {
        let event =
            [
                "UID:\(uid)", "DTSTAMP:20270101T000000Z", "SEQUENCE:\(sequence)", "SUMMARY:\(title)",
                "DTSTART;TZID=Europe/Berlin:\(start)", "DTEND;TZID=Europe/Berlin:\(end)",
                "ORGANIZER;CN=Sookie St. James:mailto:\(sookie)", "ATTENDEE;PARTSTAT=\(answer);RSVP=TRUE:mailto:\(me)",
                "ATTENDEE;CN=Luke;PARTSTAT=NEEDS-ACTION:mailto:luke@example.invalid",
            ] + extra
        let events = ([event] + parts.map { ["UID:\(uid)", "DTSTAMP:20270101T000000Z"] + $0 })
            .flatMap { ["BEGIN:VEVENT"] + $0 + ["END:VEVENT"] }
        return
            (["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//tests//EN"] + [method.map { "METHOD:\($0)" }].compactMap(\.self)
            + events + ["END:VCALENDAR", ""]).joined(separator: "\r\n")
    }

    static func invitation(_ ics: String) throws -> CalendarInvitation {
        let method = try ICalendar.parse(ics).method ?? "REQUEST"
        return try #require(
            CalendarInvitation.invitations(
                schedulingJSON: try CalendarInvitationTests.scheduling(method: method, ics)
            ).first)
    }

    // MARK: Mirror

    /// What a sync would have written for the event.
    @discardableResult
    func hold(_ ics: String, in calendar: Int64? = nil, name: String = "held") async throws -> Int64 {
        let write = try #require(
            CalendarObjectWrite(
                calendar: try ICalendar.parse(ics), ics: ics, href: "\(name).ics", etag: "\"1\"",
                ownAddresses: [Self.me]))
        return try #require(
            try await store.upsert(calendarObjects: [write], calendarId: calendar ?? personal).first)
    }

    @discardableResult
    func message(
        _ remoteId: Int64, subject: String = "Menu tasting", text: String? = nil, html: String? = nil,
        ics: String? = nil, sentAt: String = "2027-01-05 08:00", thread: String? = nil, login: Int = 0,
        from: String = sookie, to: [EnvelopeAddress] = [], unsubscribe: String? = nil
    ) async throws -> Int64 {
        let sent = Int64(try date(sentAt).timeIntervalSince1970)
        let id = try #require(
            try await store.upsert(envelopes: [
                EnvelopeWrite(
                    remoteId: remoteId, mailboxId: inboxes[login], accountId: accounts[login].id, sentAt: sent,
                    syncedAt: sent, messageId: "<\(remoteId)@example.invalid>",
                    threadRootId: thread ?? "<\(remoteId)@example.invalid>", subject: subject, fromEmail: from,
                    fromLabel: "Sookie St. James",
                    addresses: [EnvelopeAddress(kind: .from, email: from, label: "Sookie St. James")] + to)
            ]).first)
        var body = MessageBodyWrite(fetchedAt: sent, plainBody: text ?? "See you there.")
        if let html {
            body.hasHtmlBody = true
            body.html = html
        }
        if let ics {
            let method = try ICalendar.parse(ics).method ?? "REQUEST"
            body.schedulingJSON = try CalendarInvitationTests.scheduling(method: method, ics)
        }
        body.unsubscribeUrl = unsubscribe
        try await store.upsert(body: body, for: id)
        return id
    }

    // MARK: The app

    func services(login: Int = 0) throws -> MessageViewServices {
        let server = try #require(URL(string: mirror.logins[login].identity.serverURL))
        return MessageViewServices(
            store: store,
            client: MailClient(
                server: server, credentials: BasicCredentials(loginName: "x", appPassword: "x"), clientVersion: "test"),
            server: server, queue: queue)
    }

    /// The shell with every login's calendars read, and a writer for each.
    func shell() async throws -> CalendarShell {
        let shell = CalendarShell(store: store, clock: mirror.clock)
        shell.catalog.watch(mirror.logins.map { ($0.sessionId, $0.identity) })
        shell.writer = { [queue] _ in queue.calendar }
        #expect(await waitUntil { shell.catalog.isLoaded && shell.catalog.logins.allSatisfy { !$0.addresses.isEmpty } })
        return shell
    }

    /// The cards of one message, observing until the test ends.
    func cards(for messageId: Int64, now: String = "2027-01-05 09:00") async throws -> Cards {
        let now = try date(now)
        let model = MessageCalendarModel(
            services: try services(), timeZone: mirror.clock.timeZone, now: { now })
        let message = try #require(try await store.message(id: messageId))
        let context = MessageCalendarModel.Context(
            messageId: messageId, remoteId: message.remoteId, accountId: message.accountId, loginId: loginId,
            subject: message.subject, sentAt: Date(timeIntervalSince1970: TimeInterval(message.sentAt)))
        return Cards(model: model, task: Task { await model.run(context) })
    }

    @MainActor
    final class Cards {
        let model: MessageCalendarModel
        private let task: Task<Void, Never>

        init(model: MessageCalendarModel, task: Task<Void, Never>) {
            self.model = model
            self.task = task
        }

        deinit { task.cancel() }

        var reading: InvitationReading? { model.invitations.first.flatMap { model.readings[$0.id] } }
    }
}

/// An editor that only remembers what it was asked to open.
@MainActor
final class FakeEventEditor: EventEditing {
    private(set) var requests: [EventEditorRequest] = []

    func edit(_ request: EventEditorRequest) { requests.append(request) }

    var seed: EventSeed? {
        if case .new(let seed) = requests.last { seed } else { nil }
    }
}
