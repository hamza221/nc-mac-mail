// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Testing
import UniformTypeIdentifiers

@testable import NextcloudMail

@Suite("Tasks, Deck cards and drops")
@MainActor
struct CalendarTasksTests {
    /// An editor that keeps what it was asked to open.
    final class RecordingEditor: EventEditing {
        private(set) var requests: [EventEditorRequest] = []
        func open(_ request: EventEditorRequest, at place: EventEditorPlace?) { requests.append(request) }

        /// The new event it was asked for last.
        var seed: EventSeed? { if case .new(let seed) = requests.last { seed } else { nil } }
    }

    private func task(_ fixture: CalendarEditingFixture, _ name: String) async throws -> UnscheduledTask {
        let tasks = fixture.shell.tasks
        #expect(await waitUntil { tasks.tasks.contains { $0.details.title == name } })
        return try #require(tasks.tasks.first { $0.details.title == name })
    }

    @Test("the panel has open tasks without a date, by calendar and title, and follows the mirror")
    func unscheduled() async throws {
        let fixture = try await CalendarEditingFixture()
        let mirror = fixture.mirror
        let inn = try await mirror.calendar("Inn", position: 1) { $0.supportsTasks = true }
        for (uid, lines, calendar) in [
            ("a", ["SUMMARY:Wine"], fixture.calendar),
            ("b", ["SUMMARY:apples", "PERCENT-COMPLETE:40"], fixture.calendar),
            ("c", ["SUMMARY:Beds"], inn), ("d", ["SUMMARY:Done", "PERCENT-COMPLETE:100"], inn),
            ("e", ["SUMMARY:Closed", "STATUS:COMPLETED"], inn), ("f", ["SUMMARY:Dated", "DUE:20270114T090000Z"], inn),
        ] {
            try await mirror.add(uid, lines, to: calendar, component: "VTODO")
        }
        let tasks = fixture.shell.tasks
        #expect(await waitUntil { tasks.tasks.map(\.details.title) == ["apples", "Wine", "Beds"] })
        #expect(tasks.tasks.first?.item.title == "apples (40%)")
        #expect(tasks.matching(try #require(CalendarSearchTerms("nothing BED"))).map(\.details.title) == ["Beds"])
        // Hiding a calendar hides its tasks, and a new colour arrives.
        try await mirror.calendar("Inn", position: 1) { $0.isEnabled = false }
        #expect(await waitUntil { tasks.tasks.map(\.details.title) == ["apples", "Wine"] })
        try await mirror.calendar("Personal", color: "#FF0000") { $0.supportsTasks = true }
        #expect(await waitUntil { tasks.tasks.first?.calendar.color.hexString == "#ff0000" })
    }

    @Test("a task dropped on the grid is due then, or on that day, and Undo takes the date away")
    func schedule() async throws {
        let fixture = try await CalendarEditingFixture()
        let grid = fixture.grid
        try await fixture.mirror.add("a", ["SUMMARY:Wine"], to: fixture.calendar, component: "VTODO")
        let changes = fixture.changes()
        await changes.schedule(
            try await task(fixture, "Wine"), at: try grid.range("2027-01-15 14:00", "2027-01-15 15:00"))
        #expect(changes.question == nil && changes.failure == nil)
        #expect(try await fixture.queued().first?.body?.lines("DUE", "DTSTART") == ["DUE:20270115T130000Z"])
        #expect(try await fixture.starts("Wine") == ["2027-01-15 14:00"])
        let tasks = fixture.shell.tasks
        #expect(await waitUntil { tasks.tasks.isEmpty })

        fixture.shell.history.undo()
        await changes.schedule(
            try await task(fixture, "Wine"), at: try grid.range("2027-01-20", "2027-01-21", allDay: true))
        #expect(try await fixture.stored("a").lines("DUE", "DTSTART") == ["DUE;VALUE=DATE:20270120"])

        // From then on it moves like an event.
        try await fixture.drag("Wine", to: try grid.range("2027-01-22", "2027-01-23", allDay: true), in: changes)
        #expect(try await fixture.stored("a").lines("DUE", "DTSTART") == ["DUE;VALUE=DATE:20270122"])
    }

    @Test("tasks open in the Tasks app and cards in Deck, only where the server has them")
    func pages() async throws {
        let mirror = try await CalendarMirrorFixture()
        let home = try await mirror.calendar("tasks")
        let board = try await mirror.calendar("app-generated--deck--board-7", position: 1) {
            $0.displayName = "Opening"
        }
        try await mirror.add("a b", ["SUMMARY:Wine", "DUE:20270114T090000Z"], to: home, component: "VTODO")
        try await mirror.add(
            "card-12", ["SUMMARY:Beds", "DUE:20270114T090000Z", "CATEGORIES:Rooms,To buy"], to: board,
            component: "VTODO")
        try await mirror.add("e", ["SUMMARY:Event", "DTSTART:20270114T090000Z"], to: home)
        let shell = CalendarShell(store: mirror.store, clock: mirror.clock)
        shell.catalog.watch(mirror.logins.map { ($0.sessionId, $0.identity) })
        #expect(await waitUntil { shell.catalog.logins.first?.calendars.count == 2 })
        let snapshot = try await mirror.snapshot("2027-01-14", "2027-01-15")
        func entry(_ title: String) throws -> CalendarEventEntry {
            try #require(snapshot.entries[try snapshot.item(title).id])
        }
        var opened: [URL] = []
        #expect(shell.taskPage(of: try entry("Wine"), open: { opened.append($0) }) == nil)
        #expect(shell.links(for: try entry("Beds")) { opened.append($0) }.isEmpty)
        #expect(try entry("Beds").event.details.categories == ["Rooms", "To buy"])

        let login = mirror.logins[0].id
        try await mirror.store.save(
            serverSnapshot: ServerSnapshotRecord(
                loginId: login, serverVersion: "36.0.0", apps: ["tasks", "deck"], checkedAt: 0))
        #expect(await waitUntil { shell.features.has(.openInTasks, loginId: login) })
        #expect(shell.taskPage(of: try entry("Event"), open: { opened.append($0) }) == nil)
        // A card is Deck's, not a task of the Tasks app.
        #expect(shell.taskPage(of: try entry("Beds"), open: { opened.append($0) }) == nil)
        let wine = shell.taskPage(of: try entry("Wine"), open: { opened.append($0) })
        try #require(wine != nil)
        wine?()
        #expect(await waitUntil { opened.count == 1 })
        for link in shell.links(for: try entry("Beds"), open: { opened.append($0) }) {
            let count = opened.count
            link.open()
            #expect(await waitUntil { opened.count == count + 1 })
        }
        let server = "https://cloud0.example.invalid/index.php/apps/"
        #expect(
            opened.map(\.absoluteString) == [
                server + "tasks/calendars/tasks/tasks/a%20b.ics", server + "deck/card/12", server + "deck/board/7",
            ])
    }

    @Test("web addresses from paths as the server spells them")
    func links() throws {
        let server = try #require(URL(string: "https://cloud.example/nc"))
        #expect(
            CalendarWebLinks.task("/nc/remote.php/dav/calendars/lorelai/to%20do/A%2FB.ics", on: server)?.absoluteString
                == "https://cloud.example/nc/index.php/apps/tasks/calendars/to%20do/tasks/A%2FB.ics")
        #expect(CalendarWebLinks.task("x.ics", on: server) == nil)
        #expect(CalendarWebLinks.deckCard("/calendars/me/app-generated--deck--board-7/note.ics", on: server) == nil)
    }

    // MARK: Drops

    @Test("what is dropped becomes a request to the editor, and nothing without one")
    func drops() async throws {
        let fixture = try await CalendarEditingFixture()
        let shell = fixture.shell
        let range = try fixture.grid.range("2027-01-14 14:00", "2027-01-14 15:00")
        #expect(CalendarChanges.dropTypes(hasEditor: false) == [.ncMailTaskDrag])
        let editor = RecordingEditor()
        shell.editor = editor
        let changes = fixture.changes()

        await changes.drop([NSItemProvider(object: "Call Luke\n\nabout the coffee\n" as NSString)], at: range)
        var seed = EventSeed(start: range.start, end: range.end)
        seed.title = "Call Luke"
        seed.notes = "about the coffee"
        #expect(editor.requests == [.new(seed)])

        let store = fixture.mirror.store
        let identity = fixture.mirror.logins[0].identity
        let account = try #require(
            try await store.upsert(accounts: [
                AccountWrite(identity: identity, remoteId: 1, name: "", emailAddress: "Inn@example.invalid")
            ]).first)
        let box = try #require(
            try await store.upsert(
                mailboxes: [
                    MailboxWrite(
                        accountId: account.id, remoteId: 1, name: "INBOX", delimiter: ".", displayName: "Inbox",
                        specialRole: "inbox", isSubscribed: true)
                ], accountId: account.id
            ).first)
        let message = try #require(
            try await store.upsert(envelopes: [
                EnvelopeWrite(
                    remoteId: 1, mailboxId: box.id, accountId: account.id, sentAt: 0, syncedAt: 0,
                    subject: "Menu tasting", fromEmail: "sookie@example.invalid", fromLabel: "Sookie",
                    addresses: [
                        EnvelopeAddress(kind: .from, email: "sookie@example.invalid", label: "Sookie"),
                        EnvelopeAddress(kind: .to, email: "inn@example.invalid", label: "Us"),
                        EnvelopeAddress(kind: .to, email: "lorelai@example.invalid", label: "Lorelai"),
                        EnvelopeAddress(kind: .cc, email: "luke@example.invalid", label: nil),
                    ])
            ]).first)
        let provider = NSItemProvider()
        provider.register(
            MessageDragPayload(messageIds: [message], sourceMailboxId: box.id, accountId: account.id))
        await changes.drop([provider], at: range)
        guard case .new(let about)? = editor.requests.last else {
            Issue.record("no request")
            return
        }
        #expect(about.title == "Menu tasting" && about.messageId == message && about.start == range.start)
        #expect(about.loginId == fixture.login)
        // Not the user, under any of their addresses, and nobody who only got a copy.
        #expect(about.attendees.map(\.email) == ["sookie@example.invalid"])

        try await fixture.mirror.add("a", ["SUMMARY:Wine"], to: fixture.calendar, component: "VTODO")
        let wine = try await task(fixture, "Wine")
        let dragged = NSItemProvider()
        dragged.register(CalendarTaskDragPayload(objectId: wine.id))
        await changes.drop([dragged], at: range)
        #expect(try await fixture.starts("Wine") == ["2027-01-14 14:00"])
        #expect(editor.requests.count == 2)
    }
}
