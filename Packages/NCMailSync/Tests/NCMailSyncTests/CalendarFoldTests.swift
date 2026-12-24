// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Testing

@testable import NCMailSync

/// Many edits, one request; and a crash or a lost answer at every point where one can happen.
@Suite("Calendar writes folded and interrupted")
struct CalendarFoldTests {
    private typealias Harness = CalendarWriteHarness

    private static let path = Harness.personalPath + "a.ics"

    // MARK: - One request

    @Test func editsMadeOfflineAreOnePut() async throws {
        let h = try await Harness()
        let seeded = try await h.seed()
        let before = try await h.snapshot()
        for title in ["One", "Two", "Three"] { try await h.edit { $0.setProperty("SUMMARY", to: title) } }
        #expect(try await h.rows().count == 3)
        await h.drainer.discardAll()
        #expect(try await h.snapshot() == before)

        for title in ["One", "Two", "Three"] { try await h.edit { $0.setProperty("SUMMARY", to: title) } }
        await h.drainer.drain()
        #expect(await h.server.log == ["PUT \(seeded.href)"])
        #expect(await h.server.headers.first?["If-Match"] == seeded.etag)
        #expect(try await h.onServer().summary == "Three")
    }

    @Test func anEditFoldsIntoTheCreation() async throws {
        let h = try await Harness()
        let href = try await h.writer.create(try Harness.standup(), in: h.personal)
        try await h.edit { $0.setProperty("SUMMARY", to: "Edited") }
        try await h.writer.move(try await h.object(), to: h.work)
        await h.drainer.drain()
        let moved = try await h.object()
        #expect(moved.href != href)
        #expect(await h.server.log == ["PUT \(moved.href)"])
        #expect(try await h.onServer(moved.href).summary == "Edited")
    }

    @Test func whatWasNeverSentIsNotDeletedThere() async throws {
        let h = try await Harness()
        try await h.writer.create(try Harness.standup(), in: h.personal)
        try await h.edit { $0.setProperty("SUMMARY", to: "Edited") }
        try await h.writer.delete(try await h.object())
        await h.drainer.drain()
        #expect(await h.server.log.isEmpty)
        #expect(try await h.rows().isEmpty)
        #expect(try await h.snapshot().isEmpty)
    }

    @Test func anEditAMoveAndAnEditAreOneMoveAndOnePut() async throws {
        let h = try await Harness()
        let seeded = try await h.seed()
        let before = try await h.snapshot()
        func change() async throws {
            try await h.edit { $0.setProperty("SUMMARY", to: "One") }
            try await h.writer.move(try await h.object(), to: h.work)
            try await h.edit { $0.setProperty("LOCATION", to: "Room 9") }
        }
        try await change()
        await h.drainer.discardAll()
        #expect(try await h.snapshot() == before)

        try await change()
        await h.drainer.drain()
        let moved = try await h.object()
        #expect(await h.server.log == ["MOVE \(seeded.href)", "PUT \(moved.href)"])
        let event = try await h.onServer(moved.href)
        #expect(event.summary == "One" && event.location == "Room 9")
        #expect(await h.server.objects[moved.href]?.etag == moved.etag)
    }

    @Test func thereAndBackAgainSendsNothing() async throws {
        let h = try await Harness()
        let seeded = try await h.seed()
        try await h.writer.move(seeded, to: h.work)
        try await h.writer.move(try await h.object(), to: h.personal)
        #expect(try await h.object().href == seeded.href)
        await h.drainer.drain()
        #expect(await h.server.log.isEmpty)
        #expect(try await h.rows().isEmpty)
    }

    @Test func deletingAfterEditsIsOneDeletion() async throws {
        let h = try await Harness()
        let seeded = try await h.seed()
        let before = try await h.snapshot()
        try await h.edit { $0.setProperty("SUMMARY", to: "One") }
        try await h.writer.move(try await h.object(), to: h.work)
        try await h.writer.delete(try await h.object())
        await h.drainer.discardAll()
        #expect(try await h.snapshot() == before)

        try await h.edit { $0.setProperty("SUMMARY", to: "One") }
        try await h.writer.move(try await h.object(), to: h.work)
        try await h.writer.delete(try await h.object())
        await h.drainer.drain()
        #expect(await h.server.log == ["DELETE \(seeded.href)"])
    }

    /// Both halves of a split can still be edited, and the new one thrown away again.
    @Test func aSplitTakesLaterEditsAlong() async throws {
        let h = try await Harness()
        let seeded = try await h.seed()
        let calendar = try ICalendar.parse(seeded.ics)
        let id = ICalRecurrenceID(rawValue: "20261012T073000Z")
        var later = try #require(calendar.component(at: id))
        later.setProperty("SUMMARY", to: "Later")
        try await h.writer.save(try calendar.changing(id, to: later, scope: .future, newUID: "future"), to: seeded)
        try await h.edit { $0.setProperty("LOCATION", to: "Room 9") }
        let future = try await h.object(uid: "future")
        try await h.writer.save(
            .updated(try ICalendar.parse(future.ics).edited { $0.setProperty("SUMMARY", to: "Much later") }),
            to: future)

        await h.drainer.drain()
        #expect(await h.server.log == ["PUT \(future.href)", "PUT \(seeded.href)"])
        #expect(try await h.onServer(future.href).summary == "Much later")
        #expect(try await h.onServer().location == "Room 9")
    }

    // MARK: - Interrupted

    /// The server acted, the answer was lost, and the app was relaunched.
    private func relaunch(_ h: Harness) async {
        #expect(await h.drainer.summary().queued == 1)
        h.clock.advance(by: 60)
        await h.server.forget()
        await h.drainer.drain()
    }

    @Test func aCreationWhoseAnswerWasLostIsNotRepeated() async throws {
        let h = try await Harness()
        let href = try await h.writer.create(try Harness.standup(), in: h.personal)
        await h.server.loseAnswer(to: "PUT")
        await h.drainer.drain()
        #expect(await h.server.objects.count == 1)

        await relaunch(h)
        // One refused PUT and a look at what is there. A second accepted one would email again.
        #expect(await h.server.objects[href]?.version == 1)
        #expect(try await h.isSettled(href))
        #expect(try await h.rows().isEmpty)
    }

    /// The first time arrived, its answer did not, and then the user moved the event once more.
    /// The server's copy differs from what the edits started on, by our own doing.
    @Test func ourOwnLostEditIsNotSomebodyElses() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.edit { $0.setTime("20261006T100000", "20261006T101500") }
        await h.server.loseAnswer(to: "PUT")
        await h.drainer.drain()
        #expect(try await h.onServer().start?.raw == "20261006T100000")

        try await h.edit { $0.setTime("20261006T110000", "20261006T111500") }
        await relaunch(h)
        #expect(try await h.onServer().start?.raw == "20261006T110000")
        #expect(try await h.rows().isEmpty)
    }

    /// Between the two PUTs of "this and future": the new series is there, the old one is not
    /// shortened yet.
    @Test func aSplitContinuesAfterACrash() async throws {
        let h = try await Harness()
        let seeded = try await h.seed()
        let calendar = try ICalendar.parse(seeded.ics)
        let id = ICalRecurrenceID(rawValue: "20261012T073000Z")
        var later = try #require(calendar.component(at: id))
        later.setProperty("SUMMARY", to: "Later")
        try await h.writer.save(try calendar.changing(id, to: later, scope: .future, newUID: "future"), to: seeded)
        await h.server.loseAnswer(to: "PUT")
        await h.drainer.drain()
        #expect(await h.server.objects.count == 2)
        #expect(try await h.onServer().recurrenceRule?.contains("UNTIL") == false)

        await relaunch(h)
        let future = try await h.object(uid: "future")
        #expect(await h.server.objects.count == 2)
        #expect(await h.server.objects[future.href]?.version == 2)
        #expect(await h.server.objects[future.href]?.etag == future.etag)
        #expect(try await h.onServer().recurrenceRule?.contains("UNTIL") == true)
        #expect(try await h.rows().isEmpty)
    }

    /// Discarded in that same state, the half that arrived is taken back.
    @Test func aHalfSentSplitCanBeDiscarded() async throws {
        let h = try await Harness()
        let seeded = try await h.seed()
        let calendar = try ICalendar.parse(seeded.ics)
        let id = ICalRecurrenceID(rawValue: "20261012T073000Z")
        var later = try #require(calendar.component(at: id))
        later.setProperty("SUMMARY", to: "Later")
        let before = try await h.snapshot()
        try await h.writer.save(try calendar.changing(id, to: later, scope: .future, newUID: "future"), to: seeded)
        await h.server.loseAnswer(to: "PUT")
        await h.drainer.drain()

        await h.drainer.discard(operationId: try #require(try await h.rows().first?.id))
        await h.drainer.drain()
        #expect(try await h.snapshot() == before)
        #expect(await h.server.objects.keys.sorted() == [seeded.href])
        #expect(try await h.rows().isEmpty)
    }

    /// Between the MOVE and what it leaves in the mirror and the queue.
    @Test func aMoveThatHappenedIsNotAnError() async throws {
        let h = try await Harness()
        let seeded = try await h.seed()
        try await h.writer.move(seeded, to: h.work)
        await h.server.loseAnswer(to: "MOVE")
        await h.drainer.drain()

        // Edited before the relaunch: the PUT goes to where it is now.
        try await h.edit { $0.setProperty("SUMMARY", to: "Edited") }
        await relaunch(h)
        let moved = try await h.object()
        #expect(moved.calendarId == h.work)
        #expect(try await h.onServer(moved.href).summary == "Edited")
        #expect(await h.server.objects.count == 1)
        #expect(try await h.rows().isEmpty)
    }

    @Test func aDeletionThatHappenedIsNotAnError() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.writer.delete(try await h.object())
        await h.server.loseAnswer(to: "DELETE")
        await h.drainer.drain()
        await relaunch(h)
        #expect(try await h.rows().isEmpty)
    }

    @Test func aCalendarThatWasCreatedGetsItsProperties() async throws {
        let h = try await Harness()
        let calendar = try await h.writer.createCalendar(CalendarChange(name: "New"), loginId: h.loginId)
        await h.server.loseAnswer(to: "MKCOL")
        await h.drainer.drain()
        try await h.writer.update(calendarId: try #require(calendar.id), CalendarChange(name: "Newer"))
        await relaunch(h)
        #expect(await h.server.bodies.last?.contains("Newer") == true)
        #expect(try await h.rows().isEmpty)
    }

    /// An imported file. The whole queue used to be read again for every object sent.
    @Test func aLargeImportDrainsInOneGo() async throws {
        let h = try await Harness()
        let started = ContinuousClock.now
        for index in 0..<500 {
            try await h.writer.create(
                try Harness.standup().edited { $0.setProperty("UID", to: "import-\(index)") }, in: h.personal)
        }
        let queued = ContinuousClock.now
        await h.drainer.drain()
        #expect(await h.server.objects.count == 500)
        #expect(try await h.rows().isEmpty)
        reportQueueMeasurement("500 events queued in \(queued - started), drained in \(ContinuousClock.now - queued)")
    }

    // MARK: - While a request is out

    /// An edit made while the one before it is on its way gets the new ETag, so it needs one
    /// request and is not taken for a conflict.
    @Test func anEditDuringARequestFollowsIt() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.edit { $0.setTime("20261006T100000", "20261006T101500") }
        let first = OperationCollapse.collapse(try await h.rows())
        try await h.edit { $0.setTime("20261006T110000", "20261006T111500") }
        try await h.drainer.sendCalendar(try #require(first.first))
        // The answer to the first did not draw over the second.
        #expect(try ICalendar.parse(try await h.object().ics).events.first?.start?.raw == "20261006T110000")
        #expect(try await h.rows().count == 1)

        await h.server.forget()
        await h.drainer.drain()
        #expect(await h.server.log == ["PUT \(Self.path)"])
        #expect(try await h.onServer().start?.raw == "20261006T110000")
        #expect(try await h.isSettled(Self.path))
    }
}

/// The login's own drainer (ADR-0149).
@Suite("The login's queue rows")
struct LoginQueueTests {
    private typealias Harness = CalendarWriteHarness

    /// Two mail accounts on one login, and all three drainers at work.
    @Test func aWriteIsSentOnceWithTwoMailAccounts() async throws {
        let h = try await Harness()
        let identity = ServerIdentity(serverURL: "https://cloud.example.com", loginName: "user")
        let accounts = try await h.store.upsert(
            accounts: [1, 2].map {
                AccountWrite(identity: identity, remoteId: $0, name: "\($0)", emailAddress: "\($0)@example.invalid")
            })
        let transport = FakeTransport()
        try await h.seed()
        try await h.edit { $0.setProperty("SUMMARY", to: "Mine") }
        #expect(try await h.rows().map(\.accountId) == [nil])

        for account in accounts {
            let drainer = OperationDrainer(
                store: h.store, client: try MirrorTest.client(transport), accountId: account.id,
                configuration: h.configuration)
            await drainer.drain()
            await drainer.retryAll()
            await drainer.discardAll()
            #expect(await drainer.summary().queued == 0)
        }
        #expect(await transport.requests.isEmpty)
        #expect(await h.server.log.isEmpty)
        #expect(try await h.rows().count == 1)

        // The loss ADR-0149 is about: the edit used to go with the mail account.
        for account in accounts { try await h.store.deleteAccount(id: account.id) }
        await h.drainer.drain()
        #expect(await h.server.count("PUT") == 1)
    }

    /// Mail settings of a login stay with its first mail account, and need one.
    @Test func aMailPreferenceNeedsAMailAccount() async throws {
        let h = try await Harness()
        await #expect(throws: OperationError.self) {
            try await h.queue.perform(.setPreference(key: "sort-order", value: "newest"), loginId: h.loginId)
        }
        let identity = ServerIdentity(serverURL: "https://cloud.example.com", loginName: "user")
        let accounts = try await h.store.upsert(accounts: [
            AccountWrite(identity: identity, remoteId: 1, name: "1", emailAddress: "1@example.invalid")
        ])
        try await h.queue.perform(.setPreference(key: "sort-order", value: "newest"), loginId: h.loginId)
        #expect(try await h.store.pendingOperations(accountId: try #require(accounts.first).id).count == 1)
        #expect(try await h.rows().isEmpty)
    }

    /// Offline nothing is tried, so nothing counts as a failure or as possibly sent.
    @Test func itWaitsForTheNetworkAndThenRunsByItself() async throws {
        let h = try await Harness()
        let woken = AsyncStream.makeStream(of: Duration.self)
        var configuration = h.configuration
        let clock = h.clock
        configuration.sleep = { duration in
            clock.advance(by: duration.components.seconds)
            woken.continuation.yield(duration)
        }
        let drainer = OperationDrainer(store: h.store, loginId: h.loginId, configuration: configuration)
        let queue = MutationQueue(store: h.store, loginDrainer: drainer, configuration: configuration)
        try await h.seed()
        await drainer.apply(conditions: MirrorConditions(isOffline: true))
        await drainer.start()

        let object = try await h.object()
        try await queue.calendar.save(
            .updated(try ICalendar.parse(object.ics).edited { $0.setProperty("SUMMARY", to: "Mine") }), to: object)
        await drainer.drain()
        #expect(await h.server.log.isEmpty)
        #expect(try await h.rows().map(\.attempts) == [0])

        // The first answer is a 503: the drainer comes back by itself when the wait is over.
        await h.server.refuse("PUT", with: 503)
        await drainer.apply(conditions: MirrorConditions())
        var waits = woken.stream.makeAsyncIterator()
        #expect(await waits.next() == .seconds(2))
        await h.server.accept("PUT")
        var left = drainer.pendingCount.makeAsyncIterator()
        while let summary = await left.next(), summary.queued > 0 {}
        #expect(try await h.onServer().summary == "Mine")

        await drainer.stop()
        try await h.edit { $0.setProperty("SUMMARY", to: "After the stop") }
        await h.server.forget()
        await drainer.wake()
        await drainer.drain()
        #expect(await h.server.log.isEmpty)
    }

    @Test func aWriteThatKeepsFailingShows() async throws {
        let h = try await Harness()
        try await h.seed()
        await h.server.refuse("PUT", with: 500)
        try await h.edit { $0.setProperty("SUMMARY", to: "Mine") }
        for _ in 0..<5 {
            await h.drainer.drain()
            h.clock.advance(by: 700)
        }
        let summary = await h.drainer.summary()
        #expect(summary.failing == 1)
        #expect(summary.failures.first?.kind == .calendarUpdate)

        await h.server.accept("PUT")
        await h.drainer.retryAll()
        #expect(await h.drainer.summary().queued == 0)
    }
}
