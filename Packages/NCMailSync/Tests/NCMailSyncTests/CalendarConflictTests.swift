// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import Testing

@testable import NCMailSync

/// Somebody else changed it too (ADR-0144).
@Suite("Calendar conflicts")
struct CalendarConflictTests {
    private typealias Harness = CalendarWriteHarness

    private static let path = Harness.personalPath + "a.ics"

    @Test func detailsMergeAndGoOutOnce() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.edit {
            $0.setProperty("DESCRIPTION", to: "Mine"); $0.setProperty("SUMMARY", to: "My title")
            $0.setTime("20261006T100000", "20261006T101500")
        }
        try await h.editOnServer {
            $0.setProperty("LOCATION", to: "Room 9"); $0.setProperty("SUMMARY", to: "Their title")
        }
        let theirs = await h.server.objects[Self.path]?.etag
        await h.drainer.drain()

        #expect(await h.server.count("PUT") == 2)
        #expect(await h.server.headers.last?["If-Match"] == theirs)
        let event = try await h.onServer()
        #expect(event.summary == "My title")
        #expect(event.eventDescription == "Mine")
        #expect(event.location == "Room 9")
        #expect(event.start?.raw == "20261006T100000")
        // The mirror has the merged text, not only what was typed here.
        #expect(try await h.isSettled(Self.path))
        #expect(try await h.isSettled(Self.path))
        #expect(try await h.rows().isEmpty)
    }

    @Test func answersOfTwoPeopleBothStay() async throws {
        let h = try await Harness()
        try await h.seed()
        let object = try await h.object()
        try await h.writer.answer(object, as: .accepted, addresses: [Harness.me])
        try await h.editOnServer { component in
            var event = ICalEvent(component: component)
            event.setParticipation(of: "bob@globex.example", to: .declined)
            component = event.component
            component.addProperty(DirectoryProperty(name: "ATTENDEE", value: "mailto:carol@example.org"))
        }
        await h.drainer.drain()

        let event = try await h.onServer()
        #expect(event.attendee(matching: Harness.me)?.partstat == .accepted)
        #expect(event.attendee(matching: "bob@globex.example")?.partstat == .declined)
        #expect(event.attendee(matching: "carol@example.org") != nil)
        #expect(event.attendee(matching: "bob@globex.example")?.role == "OPT-PARTICIPANT")
    }

    /// An acceptance that arrived meanwhile was for the old time (ADR-0172).
    @Test func aNewTimeOfOursDropsAnswersToTheOldOne() async throws {
        let h = try await Harness()
        try await h.seed()
        let object = try await h.object()
        let calendar = try ICalendar.parse(object.ics)
        let first = ICalRecurrenceID(rawValue: "20261006T073000Z")
        var moved = try #require(calendar.component(at: first))
        moved.setTime("20261006T140000", "20261006T141500")
        try await h.writer.save(try calendar.changing(first, to: moved, scope: .series), to: object)
        try await h.editOnServer { component in
            var event = ICalEvent(component: component)
            event.setParticipation(of: Harness.me, to: .accepted)
            component = event.component
        }
        await h.drainer.drain()
        let event = try await h.onServer()
        #expect(event.start?.raw == "20261006T140000")
        #expect(event.attendees.allSatisfy { $0.partstat == .needsAction })
    }

    /// Both moved it, and both changed something else as well.
    private func timeConflict() async throws -> Harness {
        let h = try await Harness()
        try await h.seed()
        try await h.edit {
            $0.setTime("20261006T100000", "20261006T101500"); $0.setProperty("DESCRIPTION", to: "Mine")
        }
        try await h.editOnServer {
            $0.setTime("20261006T150000", "20261006T151500"); $0.setProperty("LOCATION", to: "Room 9")
        }
        await h.drainer.drain()
        return h
    }

    @Test func twoTimesWaitForTheUser() async throws {
        let h = try await timeConflict()
        #expect(await h.server.count("PUT") == 1)
        #expect(try await h.onServer().start?.raw == "20261006T150000")

        let conflict = try await h.conflict()
        #expect(conflict.reason == .time)
        #expect(conflict.href == Self.path)
        #expect(conflict.mine?.events.first?.start?.raw == "20261006T100000")
        #expect(conflict.theirs?.events.first?.start?.raw == "20261006T150000")
        #expect(await h.drainer.summary().failing == 1)
        #expect(try await h.queue.pendingDAVWrites(loginId: h.loginId).first?.isConflicted == true)

        // Neither time nor Retry decides it.
        h.clock.advance(by: 86_400)
        await h.drainer.drain()
        #expect(await h.server.count("PUT") == 1)
        await h.drainer.retryAll()
        #expect(try await h.conflict().reason == .time)
        #expect(try await h.onServer().start?.raw == "20261006T150000")
    }

    @Test func mineTakesMyTimeAndKeepsTheirDetails() async throws {
        let h = try await timeConflict()
        try await h.writer.resolve(try await h.conflict().id, loginId: h.loginId, keeping: .mine)
        await h.drainer.drain()
        let event = try await h.onServer()
        #expect(event.start?.raw == "20261006T100000")
        #expect(event.location == "Room 9")
        #expect(event.eventDescription == "Mine")
        #expect(try await h.isSettled(Self.path))
        #expect(try await h.rows().isEmpty)
    }

    @Test func theirsTakesTheirTimeAndKeepsMyDetails() async throws {
        let h = try await timeConflict()
        try await h.writer.resolve(try await h.conflict().id, loginId: h.loginId, keeping: .theirs)
        #expect(try ICalendar.parse(try await h.object().ics).events.first?.start?.raw == "20261006T150000")
        await h.drainer.drain()
        let event = try await h.onServer()
        #expect(event.start?.raw == "20261006T150000")
        #expect(event.location == "Room 9")
        #expect(event.eventDescription == "Mine")
    }

    @Test func theirsSendsNothingWhenOnlyTheTimeWasMine() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.edit { $0.setTime("20261006T100000", "20261006T101500") }
        try await h.editOnServer { $0.setTime("20261006T150000", "20261006T151500") }
        await h.drainer.drain()
        try await h.writer.resolve(try await h.conflict().id, loginId: h.loginId, keeping: .theirs)
        await h.drainer.drain()
        #expect(await h.server.count("PUT") == 1)
        #expect(try await h.isSettled(Self.path))
        #expect(try await h.rows().isEmpty)
    }

    /// The server's version is in the row already, and it is what is true.
    @Test func discardingAConflictShowsTheServersVersion() async throws {
        let h = try await timeConflict()
        await h.drainer.discard(operationId: try await h.conflict().id)
        #expect(try await h.isSettled(Self.path))
        #expect(h.refreshed.all == [h.personal])
        await #expect(throws: CalendarWriteError.noSuchConflict) {
            try await h.writer.resolve(1, loginId: h.loginId, keeping: .mine)
        }
    }

    // MARK: - Deleted there

    private func deletedThere() async throws -> Harness {
        let h = try await Harness()
        try await h.seed()
        try await h.edit { $0.setProperty("SUMMARY", to: "Mine") }
        await h.server.remove(Self.path)
        await h.drainer.drain()
        return h
    }

    @Test func anEventDeletedThereIsNotCreatedAgain() async throws {
        let h = try await deletedThere()
        #expect(await h.server.objects.isEmpty)
        let conflict = try await h.conflict()
        #expect(conflict.reason == .deleted)
        #expect(conflict.theirs == nil)

        try await h.writer.resolve(conflict.id, loginId: h.loginId, keeping: .theirs)
        #expect(try await h.snapshot().isEmpty)
        #expect(try await h.rows().isEmpty)
    }

    @Test func unlessTheUserSaysSo() async throws {
        let h = try await deletedThere()
        try await h.writer.resolve(try await h.conflict().id, loginId: h.loginId, keeping: .mine)
        await h.drainer.drain()
        #expect(try await h.onServer().summary == "Mine")
        #expect(try await h.rows().isEmpty)
    }

    // MARK: - The rest

    @Test func aSecondChangeInTheSameMomentParks() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.edit { $0.setProperty("DESCRIPTION", to: "Mine") }
        try await h.editOnServer { $0.setProperty("LOCATION", to: "Room 8") }
        let third = try Harness.standup().edited { $0.setProperty("LOCATION", to: "Room 9") }
        await h.server.changeAfterRead(to: third.text)
        await h.drainer.drain()
        #expect(try await h.conflict().reason == .changedAgain)
        #expect(await h.server.count("PUT") == 2)

        try await h.writer.resolve(try await h.conflict().id, loginId: h.loginId, keeping: .mine)
        await h.drainer.drain()
        #expect(try await h.onServer().location == "Room 9")
        #expect(try await h.onServer().eventDescription == "Mine")
    }

    @Test func aRefusedWriteIsParkedAndNotForgotten() async throws {
        let h = try await Harness()
        try await h.seed()
        let before = try await h.snapshot()
        await h.server.refuse("PUT", with: 403)
        try await h.edit { $0.setProperty("SUMMARY", to: "Mine") }
        await h.drainer.drain()
        #expect(try await h.conflict().reason == .refused)

        try await h.writer.resolve(try await h.conflict().id, loginId: h.loginId, keeping: .theirs)
        #expect(try await h.snapshot() == before)
        #expect(try await h.rows().isEmpty)
    }

    @Test func aSecondEventOfOneUIDIsAsked() async throws {
        let h = try await Harness()
        let theirs = Harness.personalPath + "theirs.ics"
        await h.server.write(try Harness.standup().text, at: theirs)
        let mine = try Harness.standup().edited { $0.setProperty("SUMMARY", to: "Mine") }
        try await h.writer.create(mine, in: h.personal)
        await h.drainer.drain()
        #expect(try await h.conflict().reason == .duplicate)

        try await h.writer.resolve(try await h.conflict().id, loginId: h.loginId, keeping: .mine)
        await h.drainer.drain()
        #expect(try await h.onServer(theirs).summary == "Mine")
        #expect(try await h.snapshot().map(\.object.href) == [theirs])
        #expect(try await h.rows().isEmpty)
    }

    @Test func deletingWinsOverAnEdit() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.writer.delete(try await h.object())
        try await h.editOnServer { $0.setProperty("SUMMARY", to: "Reworded") }
        await h.drainer.drain()
        #expect(await h.server.objects.isEmpty)
        #expect(try await h.rows().isEmpty)
    }

    @Test func aSplitOnATimeConflictIsUndoneByTheirs() async throws {
        let h = try await Harness()
        try await h.seed()
        let object = try await h.object()
        let calendar = try ICalendar.parse(object.ics)
        let id = ICalRecurrenceID(rawValue: "20261012T073000Z")
        var later = try #require(calendar.component(at: id))
        later.setProperty("SUMMARY", to: "Later")
        try await h.writer.save(try calendar.changing(id, to: later, scope: .future, newUID: "future"), to: object)
        try await h.editOnServer { $0.setTime("20261006T150000", "20261006T151500") }
        await h.drainer.drain()
        // The new series arrived first. Nothing is lost, and there are two for now.
        #expect(await h.server.objects.count == 2)

        try await h.writer.resolve(try await h.conflict().id, loginId: h.loginId, keeping: .theirs)
        await h.drainer.drain()
        #expect(await h.server.objects.keys.sorted() == [Self.path])
        #expect(try await h.snapshot(uid: "future").isEmpty)
        #expect(try await h.isSettled(Self.path))
    }

    // MARK: - While an editor is open

    @Test func anEditorsWorkGoesOntoWhatArrivedMeanwhile() async throws {
        let h = try await Harness()
        let opened = try await h.seed()
        try await h.seed(try Harness.standup().edited { $0.setProperty("LOCATION", to: "Room 9") })
        let edited = try ICalendar.parse(opened.ics).edited { $0.setProperty("SUMMARY", to: "Mine") }
        try await h.writer.save(.updated(edited), to: opened)
        await h.drainer.drain()
        #expect(await h.server.count("PUT") == 1)
        #expect(try await h.onServer().location == "Room 9")
        #expect(try await h.onServer().summary == "Mine")
    }

    @Test func anEditorIsToldWhenTheEventMovedUnderIt() async throws {
        let h = try await Harness()
        let opened = try await h.seed()
        try await h.seed(try Harness.standup().edited { $0.setTime("20261006T150000", "20261006T151500") })
        let edited = try ICalendar.parse(opened.ics).edited { $0.setTime("20261006T100000", "20261006T101500") }
        await #expect(throws: CalendarWriteError.changedSinceOpened) {
            try await h.writer.save(.updated(edited), to: opened)
        }
        #expect(try await h.rows().isEmpty)
    }

    // MARK: - The merge itself

    @Test func datesOfASeriesMergeOneByOne() throws {
        let base = try Harness.standup()
        func date(_ day: String, _ title: String) throws -> ICalComponent {
            var component = try #require(base.events.first).component
            component.removeProperties("RRULE")
            component.setProperty("RECURRENCE-ID", to: "202610\(day)T073000Z")
            component.setProperty("SUMMARY", to: title)
            return component
        }
        var mine = base
        mine.root.components.append(try date("07", "Mine"))
        var theirs = base
        theirs.root.components.append(try date("08", "Theirs"))
        guard case .merged(let merged) = CalendarMerge.merge(mine: mine, onto: theirs, base: base) else {
            Issue.record("expected a merge")
            return
        }
        #expect(merged.events.compactMap(\.summary) == ["Daily standup", "Theirs", "Mine"])

        // One date written in local time and in UTC is one date.
        var local = try date("07", "Mine")
        local.setProperty(
            "RECURRENCE-ID", to: "20261007T093000",
            parameters: [DirectoryParameter(name: "TZID", values: ["Europe/Berlin"])])
        var other = base
        other.root.components.append(local)
        guard case .merged(let one) = CalendarMerge.merge(mine: mine, onto: other, base: other) else {
            Issue.record("expected a merge")
            return
        }
        #expect(one.events.count == 2)
    }

    /// A date I changed that they removed, and one I removed that they moved.
    @Test func aRemovedDateAgainstAChangedOneIsAQuestionOfTime() throws {
        let standup = try Harness.standup()
        var override = try #require(standup.events.first).component
        override.removeProperties("RRULE")
        override.setProperty("RECURRENCE-ID", to: "20261007T073000Z")
        var with = standup
        with.root.components.append(override)
        var changed = standup
        var moved = override
        moved.setTime("20261007T120000", "20261007T121500")
        changed.root.components.append(moved)

        #expect(CalendarMerge.merge(mine: changed, onto: standup, base: with) == .timeConflict)
        #expect(CalendarMerge.merge(mine: standup, onto: changed, base: with) == .timeConflict)
        // Untouched on one side: the other's removal stands.
        #expect(CalendarMerge.merge(mine: with, onto: standup, base: with) == .merged(standup))
    }
}
