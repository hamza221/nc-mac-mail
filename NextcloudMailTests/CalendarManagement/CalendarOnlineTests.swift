// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// The sheets that need the server: what they show when it agrees, refuses, or is not there.
@Suite("Calendar management: online")
@MainActor
struct CalendarOnlineTests {
    /// Runs what a view does with `.task`, for as long as `body` takes.
    private func whileShown(
        _ observe: @escaping @MainActor () async -> Void, _ body: () async throws -> Void
    ) async throws {
        let task = Task { await observe() }
        defer { task.cancel() }
        try await body()
    }

    private func sharing(_ f: CalendarManagementFixture) throws -> CalendarSharingModel {
        CalendarSharingModel(try f.info(f.own), login: f.catalogLogin, center: f.center)
    }

    private let alice = CalendarSharee(
        principal: "principal:principals/users/alice",
        url: URL(string: "https://cloud0.example.invalid/remote.php/dav/principals/users/alice/"),
        name: "Alice")

    // MARK: - Sharing

    @Test("read, then edit, then nobody: the sheet and the list follow the database")
    func share() async throws {
        let f = try await CalendarManagementFixture()
        await f.server.answer("POST", status: 200)
        try await f.server.answer(
            "PROPFIND",
            with: [
                "dav-calendar-state-read-ws55.xml", "dav-calendar-state-edit-ws55.xml",
                "dav-calendar-state-private-ws55.xml",
            ])
        let model = try sharing(f)
        try await whileShown(model.observe) {
            #expect(await waitUntil { model.record != nil })
            #expect(model.canShare && model.canPublish && model.canAllowEditing && model.shares.isEmpty)
            await model.share(with: alice)
            #expect(await waitUntil { model.shares.map(\.canWrite) == [false] })
            #expect(await waitUntil { f.center.find(f.own)?.calendar.isShared == true })
            await model.setCanWrite(try #require(model.shares.first), true)
            #expect(await waitUntil { model.shares.map(\.canWrite) == [true] })
            await model.remove(try #require(model.shares.first))
            #expect(await waitUntil { model.shares.isEmpty && f.center.find(f.own)?.calendar.isShared == false })
            #expect(model.failure == nil && model.busy.isEmpty)
        }
    }

    @Test("a share the server skips, a refusal and no connection are three different things")
    func shareFails() async throws {
        let f = try await CalendarManagementFixture()
        await f.server.answer("POST", status: 200)
        try await f.server.answer("PROPFIND", with: ["dav-calendar-state-private-ws55.xml"])
        let model = try sharing(f)
        await model.share(with: alice)
        #expect(model.failure == "Your server did not share this calendar with Alice.")
        await f.server.forget()
        await f.server.answer("POST", status: 500)
        await model.share(with: alice)
        #expect(model.failure == "Your server could not do this. Try again later.")
        await f.server.goOffline()
        await model.publish()
        #expect(model.failure == "There is no connection to your server. Nothing was changed.")
        f.center.isOffline = { true }
        #expect(model.isOffline)
        #expect(try await f.record(f.own).shares.isEmpty)
    }

    @Test("a public link is made and taken away, and the server emails it")
    func publish() async throws {
        let f = try await CalendarManagementFixture()
        await f.server.answer("POST", "/public/sendmail", status: 200, body: "[]")
        await f.server.answer("POST", status: 202)
        try await f.server.answer(
            "PROPFIND",
            with: [
                "dav-calendar-state-private-ws55.xml", "dav-calendar-publish-url-ws46.xml",
                "dav-calendar-state-published-ws55.xml", "dav-calendar-state-private-ws55.xml",
            ])
        let model = try sharing(f)
        try await whileShown(model.observe) {
            #expect(await waitUntil { model.record != nil })
            await model.publish()
            #expect(await waitUntil { model.links.page != nil && model.links.embedCode != nil })
            #expect(await !model.email(to: "nobody"))
            #expect(model.failure == "That is not an email address.")
            #expect(model.serverSendsLink)
            #expect(await model.email(to: " luke@example.com "))
            #expect(model.notice == "The link was sent to luke@example.com.")
            #expect(await f.server.log.last?.body.contains("luke@example.com") == true)
            await model.unpublish()
            #expect(await waitUntil { model.links.publicLink == nil })
        }
    }

    @Test("without the Calendar app there is no page and no email from the server")
    func withoutTheApp() async throws {
        let f = try await CalendarManagementFixture(apps: [])
        try await f.store.setCalendarSharing(
            sharesJSON: "[]", publishURL: "https://cloud0.example.invalid/remote.php/dav/public-calendars/t",
            calendarId: f.own)
        let model = try sharing(f)
        try await whileShown(model.observe) {
            #expect(await waitUntil { model.links.subscription != nil })
            #expect(!model.serverSendsLink && model.links.page == nil && model.links.embedCode == nil)
            #expect(model.links.message(calendar: "Inn") != nil)
        }
    }

    @Test("who has it already is not found again, and an empty field finds nobody")
    func search() async throws {
        let f = try await CalendarManagementFixture()
        try await f.answerWhoIAm()
        try await f.server.answer("REPORT", with: ["dav-principal-search-ws46.xml"])
        let search = CalendarPeopleSearch(sessionId: f.sessionId, loginId: f.login, center: f.center, pause: .zero)
        search.term = " ali "
        await search.search()
        #expect(search.phase == .answered)
        #expect(search.results(except: []).map(\.principal) == [alice.principal])
        #expect(search.results(except: [alice.principal]).isEmpty)
        search.term = ""
        await search.search()
        #expect(search.phase == .idle && search.results(except: []).isEmpty)
        await f.server.goOffline()
        // The last answer is still shown, and that it is old as well.
        search.term = "ali"
        await search.search()
        #expect(search.phase == .failed && search.results(except: []).count == 1)
    }

    // MARK: - Trash bin

    private func item(
        _ name: String, _ kind: CalendarTrash.Item.Kind = .event, in calendar: Int64? = nil, canChange: Bool = true
    ) -> CalendarTrash.Item {
        CalendarTrash.Item(
            url: URL(filePath: "/trash/\(name)"), kind: kind, title: name, calendarId: calendar, canChange: canChange)
    }

    @Test("the calendar an event came from says who may restore it")
    func trashRights() async throws {
        let f = try await CalendarManagementFixture()
        try await f.keepTrash(
            CalendarTrash(
                retentionDays: 30, bin: URL(filePath: "/bin/"),
                items: [
                    item("Tasting", in: f.own), item("Exam", in: f.feed), item("Old", .calendar),
                    item("Theirs", .calendar, canChange: false), item("  ", in: 99),
                ]))
        await f.server.goOffline()
        let model = CalendarTrashModel(login: f.sessionId, center: f.center)
        try await whileShown(model.show) {
            #expect(await waitUntil { model.lines != nil && model.phase != .asking })
            // The last list stays, and the failure is told beside it.
            #expect(model.phase == .failed("There is no connection to your server. Nothing was changed."))
            #expect(model.lines?.map(\.canChange) == [true, false, true, false, true])
            #expect(model.lines?.first?.calendar?.name == "Dragonfly Inn")
            #expect(model.lines?.last?.title == "Untitled event")
            #expect(model.hasReadOnly && model.canEmpty && !model.isOff && model.retentionDays == 30)
            model.askToEmpty()
            #expect(model.question == .empty(count: 3))
            f.center.isOffline = { true }
            #expect(!model.canEmpty)
        }
    }

    @Test("restoring asks the server, and what comes back is the server's list")
    func restore() async throws {
        let f = try await CalendarManagementFixture()
        try await f.answerWhoIAm()
        try await f.server.answer("REPORT", with: ["dav-trash-objects-ws46.xml", "dav-sync-empty.xml"])
        await f.server.answer("MOVE", status: 201)
        let model = CalendarTrashModel(login: f.sessionId, center: f.center)
        try await whileShown(model.show) {
            #expect(await waitUntil { model.phase == .answered && model.lines?.count == 2 })
            let event = try #require(model.lines?.first { $0.item.kind == .event })
            #expect(event.title == "WS46 fixture event" && event.calendar?.id == f.own)
            await model.restore(event)
            #expect(await waitUntil { model.lines?.map(\.item.kind) == [.calendar] })
            #expect(await f.server.log.contains { $0.method == "MOVE" && $0.path.contains("/trashbin/objects/") })
        }
    }

    @Test("deleting for good asks first, says what is lost, and tells when it was refused")
    func deleteForever() async throws {
        let f = try await CalendarManagementFixture()
        try await f.answerWhoIAm()
        try await f.server.answer("REPORT", with: ["dav-trash-objects-ws46.xml"])
        await f.server.answer("DELETE", status: 403)
        let model = CalendarTrashModel(login: f.sessionId, center: f.center)
        try await whileShown(model.show) {
            #expect(await waitUntil { model.phase == .answered && model.lines?.count == 2 })
            let calendar = try #require(model.lines?.first { $0.item.kind == .calendar })
            model.question = .delete(calendar)
            #expect(model.question?.message.contains("everybody it was shared with") == true)
            #expect(await !f.server.log.contains { $0.method == "DELETE" })
            await model.confirm()
            #expect(model.phase == .failed("Your server refused this for at least one of them."))
            #expect(model.lines?.count == 2 && model.question == nil && model.busy.isEmpty)
        }
    }

    // MARK: - Delegates

    @Test("delegates are listed, added, changed and revoked")
    func delegates() async throws {
        let f = try await CalendarManagementFixture()
        try await f.answerWhoIAm()
        try await f.server.answer("PROPPATCH", with: ["dav-delegates-set-ws46.xml"])
        let model = CalendarDelegatesModel(login: f.catalogLogin, center: f.center)
        try await whileShown(model.observe) {
            #expect(await waitUntil { model.delegates?.map(\.access) == [.write] })
            // Alice is one already.
            #expect(model.found.isEmpty)
            let delegate = try #require(model.delegates?.first)
            await model.setAccess(delegate, .write)
            #expect(await !f.server.log.contains { $0.method == "PROPPATCH" })
            await model.setAccess(delegate, .read)
            #expect(await f.server.log.filter { $0.method == "PROPPATCH" }.count == 2)
            model.revoking = delegate
            await model.confirmRevoking()
            #expect(model.failure == nil && model.revoking == nil)
            #expect(await f.server.log.filter { $0.method == "PROPPATCH" }.count == 3)
        }
        await f.server.goOffline()
        await model.add(alice, .read)
        #expect(model.failure == "There is no connection to your server. Nothing was changed.")
    }

    @Test("a login that is not running says that one has to sign in")
    func signedOut() async throws {
        let f = try await CalendarManagementFixture()
        f.center.manager = { _ in nil }
        let model = CalendarTrashModel(login: f.sessionId, center: f.center)
        await model.refresh()
        #expect(model.phase == .failed("Sign in again to do this."))
    }

    @Test func aLimitSaysHowLong() {
        #expect(
            CalendarManagementText.failure(.rateLimited(retryAfter: .seconds(100)), refused: "")
                .hasSuffix("Try again in 100 seconds."))
    }
}
