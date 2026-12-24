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

    // MARK: - Half done

    /// Splits the stand-up from its second week on, with the shortening of the first series
    /// answered by `status`.
    private func halfSplit(_ h: Harness, status: Int) async throws -> CalendarObjectRecord {
        let seeded = try await h.seed()
        let calendar = try ICalendar.parse(seeded.ics)
        let id = ICalRecurrenceID(rawValue: "20261012T073000Z")
        var later = try #require(calendar.component(at: id))
        later.setProperty("SUMMARY", to: "Later")
        try await h.writer.save(try calendar.changing(id, to: later, scope: .future, newUID: "future"), to: seeded)
        await h.server.refuse("PUT \(seeded.href)", with: status)
        await h.drainer.drain()
        #expect(await h.server.objects.count == 2)
        return seeded
    }

    /// The new series is on the server when it is edited here, and the row still waits.
    @Test func anEditOfAHalfThatArrivedIsNotLost() async throws {
        let h = try await Harness()
        let seeded = try await halfSplit(h, status: 503)
        let future = try await h.object(uid: "future")
        try await h.writer.save(
            .updated(try ICalendar.parse(future.ics).edited { $0.setProperty("SUMMARY", to: "Much later") }),
            to: future)
        // Somebody else was there as well.
        try await h.editOnServer(future.href) { $0.setProperty("LOCATION", to: "Room 9") }

        await h.server.accept("PUT \(seeded.href)")
        h.clock.advance(by: 60)
        await h.drainer.drain()
        #expect(try await h.onServer(future.href).summary == "Much later")
        #expect(try await h.onServer(future.href).location == "Room 9")
        #expect(try await h.object(uid: "future").summary == "Much later")
        #expect(try await h.rows().isEmpty)
    }

    /// The second half was refused. That says nothing about the first.
    @Test func discardingASplitThatWasRefusedHalfwayTakesTheFirstHalfBack() async throws {
        let h = try await Harness()
        let seeded = try await halfSplit(h, status: 403)
        await h.drainer.discard(operationId: try #require(try await h.rows().first?.id))
        await h.drainer.drain()
        #expect(await h.server.objects.keys.sorted() == [seeded.href])
        #expect(try await h.snapshot(uid: "future").isEmpty)
        #expect(try await h.rows().isEmpty)
    }

    @Test func discardingAMoveWhoseEditWasRefusedMovesItBack() async throws {
        let h = try await Harness()
        let seeded = try await h.seed()
        let before = try await h.snapshot()
        try await h.writer.move(seeded, to: h.work)
        try await h.edit { $0.setProperty("SUMMARY", to: "Edited") }
        let moved = try await h.object()
        await h.server.refuse("PUT \(moved.href)", with: 403)
        await h.drainer.drain()
        #expect(await h.server.objects.keys.sorted() == [moved.href])

        await h.drainer.discard(operationId: try #require(try await h.rows().first?.id))
        #expect(try await h.snapshot() == before)
        await h.drainer.drain()
        #expect(await h.server.objects.keys.sorted() == [seeded.href])
        #expect(try await h.rows().isEmpty)
        #expect(await h.server.count("PUT") == 1)
    }

    /// The edit arrived and its answer did not. Discarded, it is undone there, and what somebody
    /// else wrote since stays.
    @Test func discardingAnEditThatMayHaveArrivedUndoesIt() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.edit { $0.setProperty("SUMMARY", to: "Mine") }
        await h.server.loseAnswer(to: "PUT")
        await h.drainer.drain()
        try await h.editOnServer { $0.setProperty("LOCATION", to: "Room 9") }

        await h.drainer.discardAll()
        #expect(try await h.object().summary == "Daily standup")
        await h.drainer.drain()
        #expect(try await h.onServer().summary == "Daily standup")
        #expect(try await h.onServer().location == "Room 9")
        #expect(try await h.rows().isEmpty)
    }

    /// Asked, the server has never seen the edit: nothing is written.
    @Test func discardingAnEditThatDidNotArriveWritesNothing() async throws {
        let h = try await Harness()
        let seeded = try await h.seed()
        try await h.edit { $0.setProperty("SUMMARY", to: "Mine") }
        await h.server.refuse("PUT", with: 503)
        await h.drainer.drain()
        await h.server.accept("PUT")
        await h.drainer.discardAll()
        await h.drainer.drain()
        #expect(await h.server.objects[seeded.href]?.version == 1)
        #expect(try await h.isSettled(seeded.href))
        #expect(try await h.rows().isEmpty)
    }

    /// Ours arrived, and somebody has replaced it since. There is nothing of ours left to undo.
    @Test func discardingAnEditSomebodyReplacedWritesNothing() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.edit { $0.setProperty("SUMMARY", to: "Mine") }
        await h.server.loseAnswer(to: "PUT")
        await h.drainer.drain()
        try await h.editOnServer { $0.setProperty("SUMMARY", to: "Theirs") }
        let version = await h.server.objects[Self.path]?.version

        await h.drainer.discardAll()
        #expect(try await h.onServer().summary == "Theirs")
        #expect(await h.server.objects[Self.path]?.version == version)
        #expect(try await h.isSettled(Self.path))
        #expect(try await h.rows().isEmpty)
    }

    /// The first attempt arrived and the second, back to the old title, did not.
    @Test func discardingLooksAtEveryAttempt() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.edit { $0.setProperty("SUMMARY", to: "Mine") }
        await h.server.loseAnswer(to: "PUT")
        await h.drainer.drain()
        try await h.edit { $0.setProperty("SUMMARY", to: "Daily standup") }
        await h.server.refuse("PUT", with: 503)
        h.clock.advance(by: 60)
        await h.drainer.drain()
        await h.server.accept("PUT")
        #expect(try await h.onServer().summary == "Mine")

        await h.drainer.discardAll()
        #expect(try await h.onServer().summary == "Daily standup")
        #expect(try await h.rows().isEmpty)
    }

    /// One date changed here, which arrived, and another one by somebody else.
    @Test func discardingPutsDatesBackAndLeavesOtherPeoplesAlone() async throws {
        let h = try await Harness()
        let object = try await h.seed()
        let calendar = try ICalendar.parse(object.ics)
        func only(_ day: String, _ summary: String, in calendar: ICalendar) throws -> ICalendar {
            let id = ICalRecurrenceID(rawValue: "202610\(day)T073000Z")
            var component = try #require(calendar.component(at: id))
            component.setProperty("SUMMARY", to: summary)
            guard case .updated(let changed) = try calendar.changing(id, to: component, scope: .occurrence) else {
                throw CalendarWriteError.noSuchConflict
            }
            return changed
        }
        let mine = try only("13", "Mine", in: calendar)
        try await h.writer.save(.updated(mine), to: object)
        await h.server.loseAnswer(to: "PUT")
        await h.drainer.drain()
        await h.server.write(try only("20", "Theirs", in: mine).text, at: Self.path)

        await h.drainer.discardAll()
        let text = try #require(await h.server.objects[Self.path]?.text)
        #expect(!text.contains("SUMMARY:Mine"))
        #expect(text.contains("SUMMARY:Theirs"))
        #expect(try await h.rows().isEmpty)
    }

    /// A new time with a new guest, discarded. Bob's answer was to the time that is taken back.
    @Test func discardingATimeTakesTheGuestAndTheAnswersBack() async throws {
        let h = try await Harness()
        let object = try await h.seed()
        let calendar = try ICalendar.parse(object.ics)
        let first = ICalRecurrenceID(rawValue: "20261006T073000Z")
        var moved = try #require(calendar.component(at: first))
        moved.setTime("20261006T140000", "20261006T141500")
        moved.addProperty(DirectoryProperty(name: "ATTENDEE", value: "mailto:carol@example.org"))
        try await h.writer.save(try calendar.changing(first, to: moved, scope: .series), to: object)
        // Scheduling writes its status on every guest, which makes nobody else's edit of it.
        await h.server.setRewritesOnPut()
        await h.server.loseAnswer(to: "PUT")
        await h.drainer.drain()
        try await h.editOnServer { component in
            var event = ICalEvent(component: component)
            event.setParticipation(of: "bob@globex.example", to: .declined)
            component = event.component
            component.setProperty("LOCATION", to: "Room 9")
        }

        await h.drainer.discardAll()
        let event = try await h.onServer()
        #expect(event.start?.raw == "20261006T093000")
        #expect(event.attendee(matching: "carol@example.org") == nil)
        #expect(event.attendee(matching: "bob@globex.example")?.partstat == .accepted)
        #expect(event.location == "Room 9")
    }

    @Test func discardingACalendarChangeUndoesOnlyWhatIsStillOurs() async throws {
        let h = try await Harness()
        try await h.writer.update(calendarId: h.personal, CalendarChange(name: "Mine", color: "#111111", order: 7))
        await h.server.loseAnswer(to: "PROPPATCH")
        await h.drainer.drain()
        await h.server.setProperty("displayname", to: "Theirs", of: Harness.personalPath)
        await h.drainer.discardAll()
        #expect(
            await h.server.properties[Harness.personalPath]
                == ["displayname": "Theirs", "calendar-color": "#0082c9", "calendar-order": "0"])

        // The same request that never went through leaves nothing to undo, and nothing is sent.
        await h.server.forget()
        try await h.writer.update(calendarId: h.personal, CalendarChange(color: "#222222"))
        await h.server.refuse("PROPPATCH", with: 503)
        await h.drainer.drain()
        await h.drainer.discardAll()
        #expect(await h.server.count("PROPPATCH") == 1)
        #expect(try await h.rows().isEmpty)
    }

    @Test func discardingACalendarChangeThatMayHaveArrivedUndoesIt() async throws {
        let h = try await Harness()
        try await h.writer.update(calendarId: h.personal, CalendarChange(name: "Mine", isMuted: true))
        await h.server.loseAnswer(to: "PROPPATCH")
        await h.drainer.drain()
        await h.drainer.discardAll()
        await h.drainer.drain()
        #expect(await h.server.bodies.last?.contains("Personal") == true)
        #expect(try await h.store.calendar(id: h.personal)?.displayName == "Personal")
        #expect(try await h.rows().isEmpty)
    }

    /// A calendar that was created and then refused its properties is there all the same.
    @Test func discardingACalendarWithoutItsPropertiesDeletesIt() async throws {
        let h = try await Harness()
        try await h.writer.createCalendar(CalendarChange(name: "New", isMuted: true), loginId: h.loginId)
        await h.server.refuse("PROPPATCH", with: 403)
        await h.drainer.drain()
        await h.drainer.discardAll()
        await h.drainer.drain()
        #expect(await h.server.calendars == [Harness.personalPath, Harness.workPath])
        #expect(try await h.rows().isEmpty)
    }

    // MARK: - What was sent, and what never was

    /// 10:00 here was replaced by 11:00 before anything was sent, and somebody else chose 10:00.
    @Test func aTimeThatWasNeverSentIsNotOurs() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.edit { $0.setTime("20261006T100000", "20261006T101500") }
        try await h.edit { $0.setTime("20261006T110000", "20261006T111500") }
        try await h.editOnServer { $0.setTime("20261006T100000", "20261006T101500") }
        await h.drainer.drain()
        #expect(try await h.conflict().reason == .time)
        #expect(try await h.onServer().start?.raw == "20261006T100000")
    }

    /// Changed, sent with the answer lost, and changed back: the server has the first change.
    @Test func changingBackIsAChangeToo() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.edit { $0.setProperty("SUMMARY", to: "Mine") }
        await h.server.loseAnswer(to: "PUT")
        await h.drainer.drain()
        try await h.edit { $0.setProperty("SUMMARY", to: "Daily standup") }
        await relaunch(h)
        #expect(try await h.onServer().summary == "Daily standup")
    }

    /// What went out was my change merged with theirs. Theirs does not become mine by that.
    @Test func whatWasMergedInStaysTheirs() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.edit { $0.setProperty("SUMMARY", to: "Mine") }
        try await h.editOnServer { $0.setProperty("LOCATION", to: "Room 9") }
        await h.server.loseAnswer(to: "PUT", after: 1)
        await h.drainer.drain()
        #expect(try await h.onServer().summary == "Mine")

        try await h.edit { $0.setProperty("DESCRIPTION", to: "More") }
        await relaunch(h)
        let event = try await h.onServer()
        #expect(event.location == "Room 9" && event.summary == "Mine" && event.eventDescription == "More")
    }

    /// The new time arrived, its answer did not, and somebody accepted it before the retry.
    @Test func anAnswerToOurNewTimeSurvivesTheRetry() async throws {
        let h = try await Harness()
        let object = try await h.seed()
        let calendar = try ICalendar.parse(object.ics)
        let first = ICalRecurrenceID(rawValue: "20261006T073000Z")
        var moved = try #require(calendar.component(at: first))
        moved.setTime("20261006T140000", "20261006T141500")
        try await h.writer.save(try calendar.changing(first, to: moved, scope: .series), to: object)
        await h.server.loseAnswer(to: "PUT")
        await h.drainer.drain()
        try await h.editOnServer { component in
            var event = ICalEvent(component: component)
            event.setParticipation(of: "bob@globex.example", to: .accepted)
            component = event.component
        }
        let version = await h.server.objects[Self.path]?.version

        await relaunch(h)
        #expect(try await h.onServer().attendee(matching: "bob@globex.example")?.partstat == .accepted)
        // Nothing was left to say, so nobody was emailed again.
        #expect(await h.server.objects[Self.path]?.version == version)
        #expect(try await h.isSettled(Self.path))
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

    /// Two wakes before the first drain has begun. Stopping has to wait for the one that runs.
    @Test func stoppingWaitsForWhatIsBeingSent() async throws {
        let h = try await Harness()
        let seeded = try await h.seed()
        let calendar = try ICalendar.parse(seeded.ics)
        let id = ICalRecurrenceID(rawValue: "20261012T073000Z")
        var later = try #require(calendar.component(at: id))
        later.setProperty("SUMMARY", to: "Later")
        try await h.writer.save(try calendar.changing(id, to: later, scope: .future, newUID: "future"), to: seeded)

        let reached = Task { await h.server.hold("PUT") }
        await h.server.waitUntilHolding()
        await h.drainer.wakeTwice()
        await reached.value
        let stopped = Flag()
        let stop = Task {
            await h.drainer.stop()
            await stopped.set()
        }
        for _ in 0..<200 { await Task.yield() }
        #expect(await !stopped.isSet)

        await h.server.release()
        await stop.value
        let sent = await h.server.count("PUT")
        for _ in 0..<200 { await Task.yield() }
        // The first request was out. The second is not begun, and the row waits for the next start.
        #expect(sent == 1)
        #expect(await h.server.count("PUT") == 1)
        #expect(try await h.rows().count == 1)

        // Not even the network coming back starts it again.
        await h.drainer.apply(conditions: MirrorConditions())
        await h.drainer.drain()
        #expect(await h.server.count("PUT") == 1)
    }

    /// An edit that arrived without an answer, on a drainer that runs by itself.
    private func lostEdit(_ h: Harness) async throws {
        try await h.seed()
        try await h.edit { $0.setProperty("SUMMARY", to: "Mine") }
        await h.server.loseAnswer(to: "PUT")
        await h.drainer.start()
        while try await h.rows().first?.attempts != 1 { await Task.yield() }
    }

    /// Sign-out follows right after, so what is being taken back has to be done by then.
    @Test func discardingWaitsForTheUndoThatIsBeingSent() async throws {
        let h = try await Harness()
        try await lostEdit(h)
        let reached = Task { await h.server.hold("REPORT") }
        await h.server.waitUntilHolding()
        let done = Flag()
        let discard = Task {
            await h.drainer.discardAll()
            await done.set()
        }
        await reached.value
        for _ in 0..<200 { await Task.yield() }
        #expect(await !done.isSet)
        await h.server.release()
        await discard.value
        #expect(try await h.onServer().summary == "Daily standup")
        #expect(try await h.rows().isEmpty)
        await h.drainer.stop()
    }

    /// Discarded while the edit before it was being sent. The pass had it on its list.
    @Test func aDiscardedEditIsNotSentByThePassUnderWay() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.edit { $0.setProperty("SUMMARY", to: "First") }
        let second = Harness.personalPath + "b.ics"
        let other = try await h.seed(
            try Harness.standup().edited { $0.setProperty("UID", to: "other") }, name: "b.ics")
        try await h.writer.save(
            .updated(try ICalendar.parse(other.ics).edited { $0.setProperty("SUMMARY", to: "Second") }), to: other)
        let reached = Task { await h.server.hold("PUT") }
        await h.server.waitUntilHolding()
        await h.drainer.wake()
        await reached.value
        let discard = Task { await h.drainer.discardAll() }
        while try await h.rows().count > 1 { await Task.yield() }
        await h.server.release()
        await discard.value
        #expect(await !h.server.log.contains("PUT \(second)"))
        #expect(try await h.rows().isEmpty)
    }

    /// Offline the undo has to wait. It counts as unsent, so sign-out asks about it, and only the
    /// answer to that question drops it.
    @Test func anUndoThatCannotBeSentIsAskedAbout() async throws {
        let h = try await Harness()
        try await lostEdit(h)
        await h.drainer.apply(conditions: MirrorConditions(isOffline: true))
        await h.drainer.discardAll()
        #expect(await h.drainer.summary().queued == 1)
        #expect(try await h.object().summary == "Daily standup")
        await h.drainer.discardAll()
        #expect(await h.drainer.summary().queued == 0)
        await h.drainer.stop()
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

private actor Flag {
    private(set) var isSet = false
    func set() { isSet = true }
}

extension OperationDrainer {
    /// In one step of the actor, so that neither drain has begun when the second is asked for.
    fileprivate func wakeTwice() {
        wake()
        wake()
    }
}
