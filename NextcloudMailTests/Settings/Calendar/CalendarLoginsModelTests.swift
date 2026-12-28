// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// What the page knows about each login, and the rows its controls leave in the queue.
@Suite("Calendar settings: logins")
@MainActor
struct CalendarLoginsModelTests {
    @MainActor
    private final class Fixture {
        let store: MailStore
        let identity = ServerIdentity(serverURL: "https://cloud.example.invalid/nc", loginName: "alice@example.invalid")
        let loginId: Int64
        var answers = true
        var asked: [String] = []
        private(set) lazy var model = CalendarLoginsModel(
            store: store, writer: { [store] _ in MutationQueue(store: store).calendar },
            check: { [unowned self] in
                asked.append($0)
                return answers
            })

        init() async throws {
            store = try MailStore.inMemory()
            loginId = try #require(try await store.ensureLogin(identity).id)
        }

        @discardableResult
        func calendar(_ name: String, change: (inout CalendarRecord) -> Void = { _ in }) async throws -> Int64 {
            var row = CalendarRecord(
                loginId: loginId, url: "https://cloud.example.invalid/nc/remote.php/dav/calendars/alice%20b/\(name)/",
                displayName: name, fetchedAt: 0)
            change(&row)
            return try #require(try await store.upsert(calendar: row).id)
        }

        func watch() { model.watch([("alice", identity)]) }
        var login: CalendarLoginsModel.Login? { model.logins.first }
        func kinds() async throws -> [String] { try await store.pendingOperations(loginId: loginId).map(\.kind) }
    }

    @Test("the choices are the calendars the server would take, and the addresses are the web's")
    func reading() async throws {
        let f = try await Fixture()
        let personal = try await f.calendar("personal") { $0.isDefaultSchedule = true }
        let work = try await f.calendar("work")
        try await f.calendar("shared") { $0.sharedBy = "/principals/users/bob/" }
        try await f.calendar("tasks") { $0.supportsEvents = false }
        try await f.calendar("feed") { $0.sourceURL = "https://a.invalid/b.ics" }
        try await f.calendar("theirs") { $0.delegatorURL = "/principals/users/bob/" }
        try await f.calendar("contact_birthdays") { $0.isWritable = false }
        try await f.store.save(
            serverSnapshot: ServerSnapshotRecord(
                loginId: f.loginId, serverVersion: "36.0.0", apps: [], checkedAt: 1_800_000_000))
        f.watch()
        #expect(await waitUntil { f.login?.snapshot != nil && f.login?.hasBirthdays == true })
        let login = try #require(f.login)
        #expect(Set(login.choices.map(\.id)) == [personal, work])
        #expect(login.defaultCalendar == personal)
        #expect(login.davAddress?.absoluteString == "https://cloud.example.invalid/nc/remote.php/dav")
        // The user's id, which is not what they sign in with.
        #expect(
            login.principalAddress?.absoluteString
                == "https://cloud.example.invalid/nc/remote.php/dav/principals/users/alice%20b/")
        #expect(
            login.availabilityPage?.absoluteString
                == "https://cloud.example.invalid/nc/index.php/settings/user/availability")
        f.model.watch([])
        #expect(f.model.logins.isEmpty)
    }

    @Test("choosing another default calendar and switching birthdays shows at once and waits in the queue")
    func changing() async throws {
        let f = try await Fixture()
        try await f.calendar("personal") { $0.isDefaultSchedule = true }
        let work = try await f.calendar("work")
        f.watch()
        #expect(await waitUntil { f.login?.choices.count == 2 })
        await f.model.setDefaultCalendar(work, of: try #require(f.login))
        #expect(await waitUntil { f.login?.defaultCalendar == work })
        await f.model.setBirthdays(true, of: try #require(f.login))
        #expect(await waitUntil { f.login?.hasBirthdays == true })
        #expect(try await f.kinds() == ["calendarDefault", "calendarBirthdays"])
        await f.model.setBirthdays(false, of: try #require(f.login))
        #expect(await waitUntil { f.login?.hasBirthdays == false })
        #expect(f.model.failure == nil)

        try await f.store.deleteCalendar(id: work)
        await f.model.setDefaultCalendar(work, of: try #require(f.login))
        #expect(f.model.failure != nil)
        f.model.stop()
    }

    @Test("a check that gets no answer says so, and the next one takes that back")
    func checking() async throws {
        let f = try await Fixture()
        f.watch()
        let login = try #require(f.login)
        f.answers = false
        await f.model.check(login)
        #expect(f.model.checks == ["alice": .failed])
        f.answers = true
        await f.model.check(login)
        #expect(f.model.checks.isEmpty && f.asked == ["alice", "alice"])
        f.model.stop()
    }
}
