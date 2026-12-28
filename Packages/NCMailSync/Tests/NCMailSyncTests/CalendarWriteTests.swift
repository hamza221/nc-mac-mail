// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import Testing

@testable import NCMailSync

/// Each kind of calendar write on a login that has no mail account: drawn at once, sent once,
/// and settled with the server's ETag.
@Suite("Calendar writes")
struct CalendarWriteTests {
    private typealias Harness = CalendarWriteHarness

    private func event(_ uid: String) -> ICalendar {
        var calendar = ICalendar()
        calendar.root.components = [
            ICalEvent(
                uid: uid, summary: "Tasting",
                start: ICalEvent.dateTimeProperty("DTSTART", utc: Date(timeIntervalSince1970: 1_800_000_000)),
                end: ICalEvent.dateTimeProperty("DTEND", utc: Date(timeIntervalSince1970: 1_800_003_600))
            ).component
        ]
        return calendar
    }

    // MARK: - One of each

    @Test func aCreatedEventIsThereAtOnceAndSentOnce() async throws {
        let h = try await Harness()
        let href = try await h.writer.create(event("new"), in: h.personal)
        #expect(try await h.object(uid: "new").etag == nil)

        await h.drainer.drain()
        #expect(await h.server.log == ["PUT \(href)"])
        #expect(await h.server.headers.first?["If-None-Match"] == "*")
        #expect(try await h.object(uid: "new").etag == h.server.objects[href]?.etag)
        #expect(try await h.rows().isEmpty)
    }

    @Test func anEditSendsTheETagAndStoresTheNewOne() async throws {
        let h = try await Harness()
        let seeded = try await h.seed()
        try await h.edit { $0.setProperty("SUMMARY", to: "Renamed") }
        let drawn = try await h.object()
        #expect(drawn.summary == "Renamed")
        #expect(drawn.id == seeded.id)

        await h.drainer.drain()
        #expect(await h.server.headers.first?["If-Match"] == seeded.etag)
        #expect(try await h.isSettled(seeded.href))
        #expect(try await h.object().etag != seeded.etag)
    }

    /// Scheduling rewrites an organiser's object, and then the PUT answers without an ETag.
    @Test func theServersTextIsReadBackWhenItChangedIt() async throws {
        let h = try await Harness()
        try await h.seed()
        await h.server.setRewritesOnPut()
        try await h.edit { $0.setProperty("SUMMARY", to: "Renamed") }
        await h.drainer.drain()

        #expect(try await h.object().ics.contains("SCHEDULE-STATUS"))
        #expect(try await h.isSettled(Harness.personalPath + "a.ics"))
    }

    @Test func aDeletedEventIsGoneAndComesBackWhole() async throws {
        let h = try await Harness()
        try await h.seed()
        let before = try await h.snapshot()
        try await h.writer.delete(try await h.object())
        #expect(try await h.snapshot().isEmpty)
        #expect(try await h.store.searchCalendarObjects("standup").isEmpty)

        await h.drainer.discardAll()
        #expect(try await h.snapshot() == before)
        #expect(before.first?.attendees.count == 3)
        #expect(try await h.store.searchCalendarObjects("standup").count == 1)

        try await h.writer.delete(try await h.object())
        await h.drainer.drain()
        #expect(await h.server.objects.isEmpty)
        #expect(try await h.rows().isEmpty)
    }

    @Test func aMoveIsOneRequestAndKeepsTheRow() async throws {
        let h = try await Harness()
        let seeded = try await h.seed()
        try await h.writer.move(seeded, to: h.work)
        let moved = try await h.object()
        #expect(moved.calendarId == h.work)
        #expect(moved.id == seeded.id)
        let pending = try #require(try await h.queue.pendingDAVWrites(loginId: h.loginId).first)
        #expect(pending.hrefs == [seeded.href, moved.href])

        await h.drainer.drain()
        #expect(await h.server.log == ["MOVE \(seeded.href)"])
        #expect(await h.server.objects.keys.sorted() == [moved.href])
        #expect(try await h.object().etag == seeded.etag)
    }

    @Test func thisAndFutureSendsTheNewSeriesFirst() async throws {
        let h = try await Harness()
        let seeded = try await h.seed()
        try await split(h)
        #expect(try await h.rows().count == 1)
        #expect(try await h.store.calendarObjects(overlapping: 0..<4_000_000_000).count == 2)

        await h.drainer.drain()
        let log = await h.server.log
        #expect(log.count == 2)
        #expect(log.last == "PUT \(seeded.href)")
        #expect(await h.server.objects.count == 2)
        #expect(try await h.onServer().recurrenceRule?.contains("UNTIL") == true)
    }

    /// Renames the series from its second week on.
    private func split(_ h: Harness) async throws {
        let object = try await h.object()
        let calendar = try ICalendar.parse(object.ics)
        let id = ICalRecurrenceID(rawValue: "20261012T073000Z")
        var component = try #require(calendar.component(at: id))
        component.setProperty("SUMMARY", to: "Later standup")
        try await h.writer.save(
            try calendar.changing(id, to: component, scope: .future, newUID: "future"), to: object)
    }

    @Test func aSplitDiscardedLeavesOneSeries() async throws {
        let h = try await Harness()
        try await h.seed()
        let before = try await h.snapshot()
        try await split(h)
        await h.drainer.discardAll()
        #expect(try await h.snapshot() == before)
        #expect(try await h.snapshot(uid: "future").isEmpty)
        #expect(await h.server.log.isEmpty)
    }

    @Test(arguments: [false, true])
    func aSplitTakenBackLeavesOneSeries(serverRewrites: Bool) async throws {
        let h = try await Harness()
        let whole = try await h.seed()
        if serverRewrites { await h.server.setRewritesOnPut() }
        try await split(h)
        await h.drainer.drain()
        try await h.writer.undoSplit(
            restoring: try ICalendar.parse(whole.ics), onto: try await h.object(),
            removing: try await h.object(uid: "future"))
        #expect(try await h.snapshot(uid: "future").isEmpty)
        await h.drainer.drain()
        #expect(await h.server.objects.keys.sorted() == [whole.href])
        #expect(try await h.onServer().recurrenceRule?.contains("UNTIL") == false)
        #expect(try await h.rows().isEmpty)
    }

    /// Somebody changed the new series, and the mirror has not heard of it.
    @Test(arguments: [true, false])
    func takingASplitBackDoesNotDeleteWhatOthersChanged(hasETag: Bool) async throws {
        let h = try await Harness()
        let whole = try ICalendar.parse(try await h.seed().ics)
        try await split(h)
        await h.drainer.drain()
        var future = try await h.object(uid: "future")
        if !hasETag {
            let row = try #require(
                CalendarObjectWrite(ics: future.ics, href: future.href, etag: nil, ownAddresses: [Harness.me]))
            try await h.store.upsert(calendarObjects: [row], calendarId: h.personal)
            future = try await h.object(uid: "future")
        }
        try await h.editOnServer(future.href) { $0.setProperty("LOCATION", to: "Room 9") }
        try await h.writer.undoSplit(restoring: whole, onto: try await h.object(), removing: future)
        await h.drainer.drain()

        #expect(try await h.onServer(future.href).location == "Room 9")
        let conflict = try await h.conflict()
        #expect(conflict.reason == .changedAgain && conflict.kind == .calendarDelete)
        // Keeping theirs shows it again; keeping mine deletes it after all.
        try await h.writer.resolve(conflict.id, loginId: h.loginId, keeping: hasETag ? .theirs : .mine)
        await h.drainer.drain()
        #expect(try await h.rows().isEmpty)
        #expect(try await h.snapshot(uid: "future").count == (hasETag ? 1 : 0))
        #expect((await h.server.objects[future.href] != nil) == hasETag)
    }

    @Test func takingASplitBackIsRefusedWhenTheMirrorHasAnotherVersion() async throws {
        let h = try await Harness()
        let whole = try ICalendar.parse(try await h.seed().ics)
        try await split(h)
        await h.drainer.drain()
        let future = try await h.object(uid: "future")
        try await h.writer.move(future, to: h.work)
        let before = try await (h.snapshot(), h.snapshot(uid: "future"), h.rows())
        await #expect(throws: CalendarWriteError.laterDatesChanged) {
            try await h.writer.undoSplit(restoring: whole, onto: try await h.object(), removing: future)
        }
        #expect(try await h.snapshot() == before.0)
        #expect(try await h.snapshot(uid: "future") == before.1)
        #expect(try await h.rows() == before.2)
    }

    // MARK: - Answers

    /// The invitation as the mail has it: METHOD, and the user has not answered.
    private func invitation() throws -> ICalendar {
        var invitation = try Harness.standup()
        invitation.root.setProperty("METHOD", to: "REQUEST")
        return invitation
    }

    @Test func anAnswerGoesOntoTheCopyTheCalendarHas() async throws {
        let h = try await Harness()
        // Newer than the mail: the organiser has renamed it since.
        let seeded = try await h.seed(
            try Harness.standup().edited {
                $0.setProperty("SEQUENCE", to: "1"); $0.setProperty("SUMMARY", to: "Renamed since")
            })
        try await h.writer.answer(try invitation(), as: .accepted, addresses: [Harness.me], in: h.work)
        #expect(try await h.object().ownPartstat == "ACCEPTED")

        await h.drainer.drain()
        #expect(await h.server.log == ["PUT \(seeded.href)"])
        #expect(await h.server.headers.first?["Schedule-Reply"] == nil)
        let event = try await h.onServer()
        #expect(event.attendee(matching: Harness.me)?.partstat == .accepted)
        #expect(event.summary == "Renamed since")
    }

    /// ADR-0093: scheduling delivered the event under a name of its own, and the mirror has not
    /// seen it yet.
    @Test func anAnswerFindsTheCopySchedulingDelivered() async throws {
        let h = try await Harness()
        let delivered = Harness.personalPath + "sabredav-1.ics"
        await h.server.write(
            try Harness.standup().edited {
                $0.setProperty("SEQUENCE", to: "1"); $0.setProperty("LOCATION", to: "Room 9")
            }.text, at: delivered)
        try await h.writer.answer(try invitation(), as: .tentative, addresses: [Harness.me], in: h.personal)
        await h.drainer.drain()

        let event = try await h.onServer(delivered)
        #expect(event.attendee(matching: Harness.me)?.partstat == .tentative)
        #expect(event.location == "Room 9")
        #expect(await h.server.objects.count == 1)
        // One row, where the server has it.
        let row = try await h.object()
        #expect(row.href == delivered)
        #expect(await h.server.objects[delivered]?.etag == row.etag)
    }

    @Test func joiningSilentlyAlsoSuppressesTheReplyOnTheServersCopy() async throws {
        let h = try await Harness()
        let delivered = Harness.personalPath + "delivered.ics"
        await h.server.write(try Harness.standup().text, at: delivered)
        let guest = "guest@example.org"
        let forwarded = try invitation().edited {
            $0.addProperty(DirectoryProperty(name: "ATTENDEE", value: "mailto:\(guest)"))
        }
        try await h.writer.answer(
            forwarded, as: .accepted, comment: "Not sent", addresses: [guest], sendReply: false, joining: true,
            in: h.personal)
        await h.drainer.drain()

        let event = try await h.onServer(delivered)
        #expect(event.attendee(matching: guest)?.partstat == .accepted)
        #expect(event.comment == nil)
        #expect(await h.server.count("PUT") == 2)
        #expect(await h.server.headers.first?["If-None-Match"] == "*")
        #expect(await h.server.headers.first?["Schedule-Reply"] == "F")
        #expect(await h.server.headers.last?["Schedule-Reply"] == "F")
    }

    @Test(arguments: [true, false])
    func foldedAnswersKeepTheLastReplyChoiceAcrossAnETagConflict(sendReply: Bool) async throws {
        let h = try await Harness()
        let held = try await h.seed()
        try await h.writer.answer(
            try invitation(), as: .tentative, addresses: [Harness.me], sendReply: !sendReply, in: h.personal)
        try await h.writer.answer(
            try invitation(), as: .accepted, addresses: [Harness.me], sendReply: sendReply, in: h.personal)
        await h.server.write(
            try Harness.standup().edited { $0.setProperty("LOCATION", to: "Elsewhere") }.text,
            at: held.href)
        await h.drainer.drain()

        let event = try await h.onServer()
        #expect(event.location == "Elsewhere")
        #expect(event.attendee(matching: Harness.me)?.partstat == .accepted)
        #expect(await h.server.count("PUT") == 2)
        let expected = sendReply ? nil : "F"
        #expect(await h.server.headers.first?["Schedule-Reply"] == expected)
        #expect(await h.server.headers.last?["Schedule-Reply"] == expected)
    }

    @Test func aSecondConflictOnTheDeliveredCopyParksTheAnswer() async throws {
        let h = try await Harness()
        let delivered = Harness.personalPath + "delivered.ics"
        await h.server.write(try Harness.standup().text, at: delivered)
        await h.server.refuse("PUT \(delivered)", with: 412)
        try await h.writer.answer(try invitation(), as: .tentative, addresses: [Harness.me], in: h.personal)
        await h.drainer.drain()

        #expect(await h.server.count("PUT") == 2)
        #expect(try await h.conflict().reason == .changedAgain)
    }

    /// The mirror got scheduling's copy while the answer was on its way.
    @Test func thereIsOneRowWhenTheMirrorWasFaster() async throws {
        let h = try await Harness()
        try await h.writer.answer(try invitation(), as: .accepted, addresses: [Harness.me], in: h.personal)
        try await h.seed(name: "sabredav-1.ics")
        await h.drainer.drain()
        #expect(try await h.snapshot().map(\.object.href) == [Harness.personalPath + "sabredav-1.ics"])
    }

    @Test func answeringOneDateLeavesTheSeriesAlone() async throws {
        let h = try await Harness()
        try await h.seed()
        var oneDate = try invitation()
        oneDate = oneDate.edited {
            $0.removeProperties("RRULE")
            let zone = [DirectoryParameter(name: "TZID", values: ["Europe/Berlin"])]
            $0.setProperty("RECURRENCE-ID", to: "20261007T093000", parameters: zone)
            $0.setTime("20261007T110000", "20261007T111500")
        }
        try await h.writer.answer(oneDate, as: .declined, addresses: [Harness.me], in: h.personal)
        await h.drainer.drain()

        let held = try #require(await h.server.objects[Harness.personalPath + "a.ics"])
        let events = try ICalendar.parse(held.text).events
        #expect(events.map { $0.attendee(matching: Harness.me)?.partstat } == [.needsAction, .declined])
    }

    /// The invitation is to the series, and the user can only not come once.
    @Test func answeringOneDateOfASeriesKeepsTheAnswerToTheRest() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.writer.answer(try invitation(), as: .accepted, addresses: [Harness.me], in: h.personal)
        let date = ICalRecurrenceID(rawValue: "20261007T073000Z")
        for answer in [ICalPartstat.tentative, .declined] {
            try await h.writer.answer(
                try invitation(), as: answer, addresses: [Harness.me], on: date, in: h.personal)
        }
        await h.drainer.drain()

        let held = try #require(await h.server.objects[Harness.personalPath + "a.ics"])
        let events = try ICalendar.parse(held.text).events
        #expect(events.map { $0.attendee(matching: Harness.me)?.partstat } == [.accepted, .declined])
        #expect(events.last?.recurrenceRule == nil)
        #expect(await h.server.count("PUT") == 1)

        let row = try await h.object()
        try await h.writer.answer(row, as: .accepted, addresses: [Harness.me], on: date)
        let again = try ICalendar.parse(try await h.object().ics).events
        #expect(again.map { $0.attendee(matching: Harness.me)?.partstat } == [.accepted, .accepted])
        await #expect(throws: CalendarWriteError.noSuchObject) {
            try await h.writer.answer(
                row, as: .accepted, addresses: [Harness.me], on: ICalRecurrenceID(rawValue: "20261007T080000Z"))
        }
    }

    /// The mirror does not know the event yet, and the series was accepted on the web.
    @Test func answeringOneDateLeavesAnAnswerGivenElsewhere() async throws {
        let h = try await Harness()
        let delivered = Harness.personalPath + "sabredav-1.ics"
        await h.server.write(
            try Harness.standup().edited {
                var event = ICalEvent(component: $0)
                event.setParticipation(of: Harness.me, to: .accepted)
                $0 = event.component
            }.text, at: delivered)
        try await h.writer.answer(
            try invitation(), as: .declined, addresses: [Harness.me],
            on: ICalRecurrenceID(rawValue: "20261007T073000Z"), in: h.personal)
        await h.drainer.drain()
        let held = try #require(await h.server.objects[delivered])
        let events = try ICalendar.parse(held.text).events
        #expect(events.map { $0.attendee(matching: Harness.me)?.partstat } == [.accepted, .declined])
        #expect(await h.server.objects.count == 1)
    }

    @Test func answeringASeriesAnswersItsChangedDatesToo() async throws {
        let h = try await Harness()
        var series = try invitation()
        var changed = try #require(series.events.first).component
        changed.removeProperties("RRULE")
        changed.setProperty("RECURRENCE-ID", to: "20261007T073000Z")
        series.root.components.append(changed)
        try await h.writer.answer(
            series, as: .tentative, comment: "  Maybe ", addresses: [Harness.me], in: h.personal)
        let events = try ICalendar.parse(try await h.object().ics).events
        #expect(events.map { $0.attendee(matching: Harness.me)?.partstat } == [.tentative, .tentative])
        #expect(events.allSatisfy { $0.comment == "Maybe" })
    }

    @Test func aStrangerCannotAnswer() async throws {
        let h = try await Harness()
        await #expect(throws: CalendarWriteError.notInvited) {
            try await h.writer.answer(try invitation(), as: .accepted, addresses: ["x@y.example"], in: h.personal)
        }
    }

    /// A row written by 1.0, which knew one calendar kind and no local object.
    @Test func anAnswerQueuedByAnOlderVersionStillGoesOut() async throws {
        let h = try await Harness()
        let href = Harness.personalPath + "old.ics"
        let payload = DAVWritePayload(
            loginId: h.loginId, calendarId: h.personal, href: href, body: try Harness.standup().text,
            before: DAVWriteSnapshot(existed: false))
        let json = try OperationPayload(dav: payload).encoded()
        try await h.store.enqueue(
            [
                PendingOperationRecord(
                    kind: "calendarPut", loginId: h.loginId, payloadJSON: json, createdAt: 1, baseSyncedAt: 1)
            ], applying: [])
        await h.drainer.drain()
        #expect(await h.server.objects[href] != nil)
        #expect(try await h.rows().isEmpty)
    }

    // MARK: - Calendars

    @Test func aNewCalendarTakesEventsBeforeItExists() async throws {
        let h = try await Harness()
        let calendar = try await h.writer.createCalendar(
            CalendarChange(name: "Été & Co", color: "#ff0000", isMuted: true), components: ["VEVENT", "VTODO"],
            loginId: h.loginId)
        let id = try #require(calendar.id)
        #expect(calendar.supportsTasks)
        #expect(calendar.url.hasPrefix("https://cloud.example.com" + Harness.home))
        // A move into it queued for an older event must not overtake the MKCOL.
        let moved = try await h.seed()
        try await h.edit { $0.setProperty("SUMMARY", to: "Renamed") }
        try await h.writer.move(moved, to: id)
        await h.drainer.drain()

        #expect(await h.server.log.map { $0.prefix { $0 != " " } } == ["MKCOL", "PROPPATCH", "MOVE", "PUT"])
        #expect(await h.server.bodies.first?.contains("Été &amp; Co") == true)
        #expect(try await h.rows().isEmpty)
    }

    @Test func eventsWaitForACalendarThatCannotBeCreatedYet() async throws {
        let h = try await Harness()
        await h.server.refuse("MKCOL", with: 429)
        let calendar = try await h.writer.createCalendar(CalendarChange(name: "New"), loginId: h.loginId)
        try await h.writer.create(event("inside"), in: try #require(calendar.id))
        let other = try await h.writer.create(event("other"), in: h.personal)
        await h.drainer.drain()
        // The limit is on calendars: an event elsewhere is not held up by it.
        #expect(await h.server.log.last == "PUT \(other)")
        #expect(try await h.rows().count == 2)

        await h.server.accept("MKCOL")
        h.clock.advance(by: 3601)
        await h.drainer.drain()
        #expect(try await h.rows().isEmpty)
        #expect(await h.server.objects.count == 2)
    }

    @Test func calendarPropertiesFoldAndComeBack() async throws {
        let h = try await Harness()
        let before = try await h.store.calendar(id: h.personal)
        try await h.writer.update(calendarId: h.personal, CalendarChange(name: "Mine", isEnabled: false))
        try await h.writer.update(
            calendarId: h.personal,
            CalendarChange(name: "Home", isTransparent: true, isMuted: true, defaultAlarmPartDay: .seconds(-900)))
        try await h.writer.update(
            calendarId: h.personal, CalendarChange(defaultAlarmFullDay: CalendarChange.Reminder.none))
        #expect(try await h.store.calendar(id: h.personal)?.displayName == "Home")
        #expect(try await h.store.calendar(id: h.personal)?.defaultAlarmPartDay == -900)

        await h.drainer.discardAll()
        #expect(try await h.store.calendar(id: h.personal) == before)

        try await h.writer.update(calendarId: h.personal, CalendarChange(name: "Mine", isEnabled: false))
        try await h.writer.update(calendarId: h.personal, CalendarChange(color: "#00ff00"))
        await h.drainer.drain()
        #expect(await h.server.count("PROPPATCH") == 1)
        let body = try #require(await h.server.bodies.last)
        #expect(body.contains("Mine") && body.contains("#00ff00") && body.contains("calendar-enabled"))
    }

    @Test func reorderingSendsOnlyWhatMoved() async throws {
        let h = try await Harness()
        let birthdays = try #require(try await h.store.calendars(loginId: h.loginId).last?.id)
        try await h.writer.reorder(calendarIds: [h.work, h.personal, birthdays])
        #expect(try await h.store.calendars(loginId: h.loginId).map(\.id) == [h.work, h.personal, birthdays])
        await h.drainer.drain()
        #expect(await h.server.count("PROPPATCH") == 2)
    }

    @Test func aDeletedCalendarComesBackWithItsEvents() async throws {
        let h = try await Harness()
        try await h.seed()
        // Still waiting when the calendar is deleted. Discarding the deletion brings it back too.
        try await h.edit { $0.setProperty("SUMMARY", to: "Renamed") }
        let before = try await h.snapshot()
        try await h.writer.deleteCalendar(h.personal)
        #expect(try await h.store.calendars(loginId: h.loginId).map(\.displayName) == ["Work", nil])
        #expect(try await h.snapshot().isEmpty)

        let deletion = try #require(try await h.rows().last?.id)
        await h.drainer.discard(operationId: deletion)
        #expect(try await h.snapshot() == before)
        #expect(try await h.rows().count == 1)

        try await h.writer.deleteCalendar(h.personal)
        await h.drainer.drain()
        #expect(await h.server.log == ["DELETE \(Harness.personalPath)"])
        #expect(try await h.store.calendar(id: h.personal) == nil)
        #expect(try await h.rows().isEmpty)
    }

    /// Ten seconds in which the server has not heard of it, also across a relaunch: the time is in the row.
    @Test func aDeletionWaitsAndCanBeTakenBack() async throws {
        let h = try await Harness()
        try await h.seed()
        let before = try await h.snapshot()
        try await h.writer.deleteCalendar(h.personal, undoFor: 10)
        #expect(try await !h.store.calendars(loginId: h.loginId).contains { $0.id == h.personal })
        await h.drainer.drain()
        h.clock.advance(by: 9)
        await h.drainer.drain()
        #expect(await h.server.log.isEmpty)

        try await h.writer.undoDeletion(ofCalendar: h.personal)
        #expect(try await h.snapshot() == before)
        #expect(try await h.rows().isEmpty)
        #expect(h.refreshed.all == [h.personal])
        h.clock.advance(by: 60)
        await h.drainer.drain()
        #expect(await h.server.log.isEmpty)

        try await h.writer.leaveCalendar(h.personal, undoFor: 10)
        h.clock.advance(by: 10)
        await h.drainer.drain()
        #expect(await h.server.log == ["DELETE \(Harness.personalPath)"])
        await #expect(throws: CalendarWriteError.noSuchCalendar) {
            try await h.writer.undoDeletion(ofCalendar: h.personal)
        }
    }

    /// The drainer takes the row between the moment Undo reads the queue and the moment it writes.
    @Test func undoIsTooLateOnceTheDeletionWasClaimed() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.writer.deleteCalendar(h.personal, undoFor: 10)
        let work = OperationCollapse.collapse(try await h.rows())
        let deletion = try #require(work.first)
        #expect(try await h.store.markInFlight(ids: deletion.absorbedIds))

        try await h.queue.discardCalendar(deletion, among: work)
        #expect(try await h.store.calendar(id: h.personal)?.isRemoved == true)
        #expect(try await h.rows().map(\.state) == [.inFlight])
        await #expect(throws: CalendarWriteError.noSuchCalendar) {
            try await h.writer.undoDeletion(ofCalendar: h.personal)
        }
    }

    /// "Retry now" must not make a row that is being sent look as if it were waiting.
    @Test func retryingLeavesTheClaimOfWhatIsBeingSent() async throws {
        let h = try await Harness()
        try await h.seed()
        try await h.writer.deleteCalendar(h.personal)
        async let held: Void = h.server.hold("DELETE")
        await h.server.waitUntilHolding()
        async let sent: Void = h.drainer.drain()
        await held
        await h.drainer.retryAll()
        await #expect(throws: CalendarWriteError.noSuchCalendar) {
            try await h.writer.undoDeletion(ofCalendar: h.personal)
        }
        await h.server.release()
        await sent
        #expect(try await h.store.calendar(id: h.personal) == nil)
    }

    @Test func leavingAReadOnlyShareNeedsNoRights() async throws {
        let h = try await Harness()
        let shared = try #require(try await h.store.calendars(loginId: h.loginId).last?.id)
        try await h.writer.leaveCalendar(shared)
        await h.drainer.drain()
        // Not on this server: gone is as good as left.
        #expect(try await h.store.calendar(id: shared) == nil)
        #expect(try await h.rows().isEmpty)
    }

    @Test func aSubscriptionIsReadOnlyFromTheStart() async throws {
        let h = try await Harness()
        let feed = try #require(URL(string: "https://feeds.example.org/holidays.ics"))
        let row = try await h.writer.subscribe(to: feed, CalendarChange(name: "Holidays"), loginId: h.loginId)
        #expect(!row.isWritable)
        #expect(row.sourceURL == feed.absoluteString)
        await #expect(throws: CalendarWriteError.readOnly) {
            try await h.writer.create(event("x"), in: try #require(row.id))
        }
        await h.drainer.drain()
        #expect(await h.server.log.map { $0.prefix { $0 != " " } } == ["MKCOL", "PROPPATCH"])
        #expect(await h.server.bodies.first?.contains(feed.absoluteString) == true)
    }

    @Test func aCalendarNobodyHeardOfIsNotDeletedThere() async throws {
        let h = try await Harness()
        let calendar = try await h.writer.createCalendar(CalendarChange(name: "Oops"), loginId: h.loginId)
        let id = try #require(calendar.id)
        try await h.writer.create(event("inside"), in: id)
        try await h.writer.deleteCalendar(id)
        await h.drainer.drain()
        #expect(await h.server.log.isEmpty)
        #expect(try await h.rows().isEmpty)
        #expect(try await h.store.calendar(id: id) == nil)
    }

    // MARK: - Refusals before anything is queued

    @Test func whatCannotWorkIsNotQueued() async throws {
        let h = try await Harness()
        var task = ICalendar()
        task.root.components = [ICalTodo(uid: "t", summary: "Buy").component]
        await #expect(throws: CalendarWriteError.unsupportedComponent) {
            try await h.writer.create(task, in: h.work)
        }
        await #expect(throws: CalendarWriteError.nothingToSave) {
            try await h.writer.create(ICalendar(), in: h.personal)
        }
        await #expect(throws: CalendarWriteError.noSuchCalendar) {
            try await h.writer.create(event("x"), in: 999)
        }
        // Saving without having changed anything.
        let seeded = try await h.seed()
        try await h.writer.save(.updated(try ICalendar.parse(seeded.ics)), to: seeded)
        #expect(try await h.rows().isEmpty)

        try await h.writer.create(task, in: h.personal)
        #expect(try await h.object(uid: "t").component == "VTODO")
    }

    // MARK: - To another login

    @Test func anEventMovesToAnotherLoginAsACopyAndADeletion() async throws {
        let store = try MailStore.inMemory()
        let here = try await Harness(store: store)
        let there = try await Harness(loginName: "second", store: store)
        let seeded = try await here.seed(event("solo"))
        try await here.writer.move(seeded, to: there.personal)
        #expect(try await store.calendarObjects(uid: "solo", loginId: here.loginId).isEmpty)
        #expect(try await store.calendarObjects(uid: "solo", loginId: there.loginId).count == 1)

        // The copy has not arrived, so the original stays on the server.
        await here.drainer.drain()
        #expect(await here.server.log.isEmpty)

        await there.drainer.drain()
        #expect(await there.server.objects.count == 1)
        await here.drainer.drain()
        #expect(await here.server.objects.isEmpty)
        #expect(try await here.rows().isEmpty)
    }

    @Test func discardingEitherHalfBringsTheEventBack() async throws {
        for half in [true, false] {
            let store = try MailStore.inMemory()
            let here = try await Harness(store: store)
            let there = try await Harness(loginName: "second", store: store)
            try await here.writer.move(try await here.seed(event("solo")), to: there.personal)
            await (half ? here : there).drainer.discardAll()
            #expect(try await store.calendarObjects(uid: "solo", loginId: here.loginId).count == 1)
            #expect(try await store.calendarObjects(uid: "solo", loginId: there.loginId).isEmpty)
            #expect(try await here.rows().isEmpty)
            #expect(try await there.rows().isEmpty)
        }
    }

    /// Removing the other login takes the copy with it. The original must not follow.
    @Test func theOriginalStaysWhenTheOtherLoginGoes() async throws {
        let store = try MailStore.inMemory()
        let here = try await Harness(store: store)
        let there = try await Harness(loginName: "second", store: store)
        try await here.writer.move(try await here.seed(event("solo")), to: there.personal)
        try await store.deleteLogin(ServerIdentity(serverURL: "https://cloud.example.com", loginName: "second"))
        await here.drainer.drain()
        #expect(await here.server.objects.count == 1)
        #expect(try await store.calendarObjects(uid: "solo", loginId: here.loginId).count == 1)
        #expect(try await here.rows().isEmpty)
    }

    @Test func aMeetingDoesNotLeaveItsLogin() async throws {
        let store = try MailStore.inMemory()
        let here = try await Harness(store: store)
        let there = try await Harness(loginName: "second", store: store)
        let meeting = try await here.seed()
        await #expect(throws: CalendarWriteError.hasAttendees) {
            try await here.writer.move(meeting, to: there.personal)
        }
        #expect(try await here.rows().isEmpty)
    }
}
