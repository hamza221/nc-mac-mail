// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// From the end of a drag to the row in the queue: who may, what is asked, what is sent, and back.
@Suite("Changing events by dragging")
@MainActor
struct CalendarChangesTests {
    private static let hour = [
        "DTSTART;TZID=Europe/Berlin:20270114T100000", "DTEND;TZID=Europe/Berlin:20270114T110000",
    ]
    private static let mine = "ORGANIZER:mailto:lorelai@example.invalid"
    private static let sookie = "ATTENDEE;CN=Sookie;PARTSTAT=ACCEPTED:mailto:sookie@example.invalid"
    private static let luke = "ATTENDEE;PARTSTAT=TENTATIVE:mailto:luke@example.invalid"
    private static let me = "ATTENDEE;PARTSTAT=ACCEPTED:mailto:lorelai@example.invalid"
    private static let weekly = hour + ["SUMMARY:Stand-up", "RRULE:FREQ=WEEKLY;COUNT=4;BYDAY=TH"]

    // MARK: Who may

    @Test("the web's rule: a writable calendar, and the user's own event or nobody's")
    func permissions() async throws {
        let fixture = try await CalendarEditingFixture()
        let mirror = fixture.mirror
        let readOnly = try await mirror.calendar("Holidays", position: 1) { $0.isWritable = false }
        let sookies = "ORGANIZER:mailto:sookie@example.invalid"
        try await mirror.add("a", Self.hour + ["SUMMARY:Nobody's"], to: fixture.calendar)
        try await mirror.add("b", Self.hour + ["SUMMARY:Mine", Self.mine, Self.sookie], to: fixture.calendar)
        try await mirror.add("c", Self.hour + ["SUMMARY:Hers", sookies, Self.me], to: fixture.calendar)
        try await mirror.add("d", Self.hour + ["SUMMARY:Holiday"], to: readOnly)
        try await mirror.add(
            "e", Self.hour + ["SUMMARY:Strange", "RRULE:FREQ=DAILY;RSCALE=CHINESE"], to: fixture.calendar)
        try await mirror.add("f", Self.weekly, to: fixture.calendar)
        let store = mirror.store
        #expect(await waitUntil { fixture.shell.catalog.logins.first?.calendars.count == 2 })
        let snapshot = try await fixture.snapshot()
        #expect(
            Set(snapshot.items.filter(\.canMove).map(\.title)) == ["Nobody's", "Mine", "Stand-up"])
        // A series stays what it is: all dates timed, or all of them days.
        #expect(try snapshot.item("Nobody's").canChangeAllDay)
        #expect(try !snapshot.item("Stand-up").canChangeAllDay)

        // Nor does a drag that comes through anyway change anything.
        let changes = fixture.changes()
        try await fixture.drag("Hers", to: try fixture.grid.range("2027-01-15 10:00", "2027-01-15 11:00"), in: changes)
        #expect(try await store.pendingOperations(loginId: fixture.login).isEmpty)
    }

    @Test("a delegate moves the delegator's meetings, and nobody else's")
    func delegation() async throws {
        let mirror = try await CalendarMirrorFixture()
        let michel = "/principals/users/michel/"
        let desk = try await mirror.calendar("Desk") { $0.delegatorURL = michel }
        try await mirror.add(
            "a", Self.hour + ["SUMMARY:His", "ORGANIZER:mailto:michel@example.invalid", Self.sookie], to: desk)
        try await mirror.add(
            "b", Self.hour + ["SUMMARY:Hers", "ORGANIZER:mailto:sookie@example.invalid", Self.luke], to: desk)
        try await mirror.store.setMetaValue(
            #"{"\#(michel)": ["michel@example.invalid"]}"#,
            forKey: MailStore.calendarDelegatorAddressesKey(loginId: mirror.logins[0].id))
        let catalog = await mirror.catalog()
        #expect(await waitUntil { catalog.logins.first?.delegators.isEmpty == false })
        let objects = try await mirror.store.calendarObjects(overlapping: 0..<4_000_000_000)
        let snapshot = try #require(
            await CalendarExpander().snapshot(
                of: objects, for: try mirror.query("2027-01-14", "2027-01-15", catalog)))
        #expect(try snapshot.item("His").canMove)
        #expect(try !snapshot.item("Hers").canMove)
    }

    // MARK: At once

    @Test("an event of one's own moves at once, in its own zone, and Undo puts it back")
    func moveAndUndo() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add("a", Self.hour + ["SUMMARY:Dentist", "SEQUENCE:2"], to: fixture.calendar)
        let changes = fixture.changes()
        try await fixture.drag(
            "Dentist", to: try fixture.grid.range("2027-01-15 12:00", "2027-01-15 13:00"), in: changes)
        #expect(changes.question == nil && changes.failure == nil)
        let row = try #require(try await fixture.queued().first)
        #expect(row.kind == OperationKind.calendarUpdate.rawValue)
        #expect(
            row.body?.lines("DTSTART", "DTEND", "SEQUENCE") == [
                "DTSTART;TZID=Europe/Berlin:20270115T120000", "DTEND;TZID=Europe/Berlin:20270115T130000",
                "SEQUENCE:3",
            ])
        #expect(try await fixture.starts("Dentist") == ["2027-01-15 12:00"])

        let notice = try #require(changes.notice)
        changes.undo(notice)
        #expect(changes.notice == nil)
        #expect(await eventually { try await fixture.starts("Dentist") == ["2027-01-14 10:00"] })
        // Numbered after the version that may have been sent.
        #expect(try await fixture.stored("a").lines("SEQUENCE") == ["SEQUENCE:4"])
        #expect(!fixture.shell.history.canUndo && !fixture.shell.history.canRedo)
    }

    @Test("both ends resize, and a day and an hour change into each other")
    func resizeAndAllDay() async throws {
        let fixture = try await CalendarEditingFixture()
        let grid = fixture.grid
        try await fixture.mirror.add("a", Self.hour + ["SUMMARY:Dentist"], to: fixture.calendar)
        let changes = fixture.changes()
        for (range, expected) in [
            (
                try grid.range("2027-01-14 10:00", "2027-01-14 11:30"),
                ["DTSTART;TZID=Europe/Berlin:20270114T100000", "DTEND;TZID=Europe/Berlin:20270114T113000"]
            ),
            (
                try grid.range("2027-01-14 09:00", "2027-01-14 11:30"),
                ["DTSTART;TZID=Europe/Berlin:20270114T090000", "DTEND;TZID=Europe/Berlin:20270114T113000"]
            ),
        ] {
            try await fixture.drag("Dentist", to: range, isResize: true, in: changes)
            #expect(try await fixture.stored("a").lines("DTSTART", "DTEND") == expected)
        }
        try await fixture.drag("Dentist", to: try grid.range("2027-01-16", "2027-01-17", allDay: true), in: changes)
        #expect(
            try await fixture.stored("a").lines("DTSTART", "DTEND") == ["DTSTART;VALUE=DATE:20270116"])
        try await fixture.drag("Dentist", to: try grid.range("2027-01-16 09:00", "2027-01-16 10:00"), in: changes)
        #expect(
            try await fixture.stored("a").lines("DTSTART", "DTEND") == [
                "DTSTART:20270116T080000Z", "DTEND:20270116T090000Z",
            ])
        // One after the other, all the way back.
        for _ in 0..<4 { fixture.shell.history.undo() }
        #expect(await eventually { try await fixture.stored("a").lines("DTSTART", "DTEND") == Self.hour })
        for _ in 0..<4 { fixture.shell.history.redo() }
        #expect(await eventually { try await fixture.starts("Dentist") == ["2027-01-16 09:00"] })
        fixture.shell.history.undo()
        #expect(await eventually { try await fixture.starts("Dentist") == ["2027-01-16 00:00"] })
    }

    // MARK: Asked

    @Test("a meeting asks first, names who is emailed, and asks them again")
    func attendees() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add(
            "a", Self.hour + ["SUMMARY:Tasting", Self.mine, Self.me, Self.sookie, Self.luke], to: fixture.calendar)
        let changes = fixture.changes()
        let target = try fixture.grid.range("2027-01-14 11:00", "2027-01-14 12:00")
        let (entry, item) = try await fixture.event("Tasting")
        await changes.change(entry, item: item, to: target, isResize: false)
        let question = try #require(changes.question)
        #expect(question.people == ["Sookie", "luke@example.invalid"])
        #expect(question.scopes == [.occurrence] && !question.isRecurring)
        // Drawn where it would go, and nothing has happened.
        #expect(changes.placed([item]).first?.range == target)
        #expect(try await fixture.rows().isEmpty)

        await changes.answer(question, nil)
        #expect(changes.question == nil && changes.notice == nil)
        #expect(changes.placed([item]) == [item])
        #expect(try await fixture.rows().isEmpty)

        await changes.change(entry, item: item, to: target, isResize: false)
        await changes.answer(try #require(changes.question), .occurrence)
        #expect(changes.notice?.isEmailed == true)
        #expect(
            try await fixture.stored("a").lines("ATTENDEE")
                == [
                    Self.me, Self.sookie, Self.luke,
                ].map { $0.contains("lorelai") ? $0 : $0.replacing(/PARTSTAT=[A-Z]+/, with: "PARTSTAT=NEEDS-ACTION") })
        // Going back, the answers that were given to the old time count again.
        fixture.shell.history.undo()
        #expect(await eventually { try await fixture.starts("Tasting") == ["2027-01-14 10:00"] })
        #expect(try await fixture.stored("a").lines("ATTENDEE") == [Self.me, Self.sookie, Self.luke])
    }

    @Test("nobody is emailed about what is over, or by a client that writes itself")
    func nobodyToEmail() async throws {
        let fixture = try await CalendarEditingFixture(now: "2027-02-20 10:00")
        let people = [Self.mine, Self.sookie]
        try await fixture.mirror.add("a", Self.hour + ["SUMMARY:Over"] + people, to: fixture.calendar)
        let changes = fixture.changes()
        try await fixture.drag("Over", to: try fixture.grid.range("2027-01-15 10:00", "2027-01-15 11:00"), in: changes)
        #expect(changes.question == nil && changes.notice?.isEmailed == false)
        // Into the future it is news.
        try await fixture.drag("Over", to: try fixture.grid.range("2027-02-25 10:00", "2027-02-25 11:00"), in: changes)
        #expect(changes.question?.people == ["Sookie"])

        let quiet = "ATTENDEE;SCHEDULE-AGENT=NONE:mailto:luke@example.invalid"
        let object = try ICalendar.parse(
            (["BEGIN:VCALENDAR", "BEGIN:VEVENT", "UID:b"] + Self.hour + [
                Self.mine, quiet, "END:VEVENT", "END:VCALENDAR",
            ])
            .joined(separator: "\r\n"))
        let (entry, _) = try await fixture.event("Over")
        let plan = try CalendarTimePlan(
            CalendarTimeRequest(
                entry, title: "", to: try fixture.grid.range("2027-02-25 10:00", "2027-02-25 11:00"), isResize: false),
            ics: String(decoding: object.serialize(), as: UTF8.self), displayZone: fixture.shell.clock.timeZone)
        #expect(plan.people(own: [], now: .distantPast).isEmpty)
    }

    @Test("a series asks how much of it, and each answer is what it says")
    func scopes() async throws {
        for (scope, expected) in [
            (ICalScope.occurrence, ["2027-01-14 10:00", "2027-01-22 12:00", "2027-01-28 10:00", "2027-02-04 10:00"]),
            (.future, ["2027-01-14 10:00", "2027-01-22 12:00", "2027-01-29 12:00", "2027-02-05 12:00"]),
            (.series, ["2027-01-15 12:00", "2027-01-22 12:00", "2027-01-29 12:00", "2027-02-05 12:00"]),
        ] {
            let fixture = try await CalendarEditingFixture()
            try await fixture.mirror.add("a", Self.weekly, to: fixture.calendar)
            let changes = fixture.changes()
            try await fixture.drag(
                "Stand-up", "2027-01-21 10:00", to: try fixture.grid.range("2027-01-22 12:00", "2027-01-22 13:00"),
                in: changes)
            let question = try #require(changes.question)
            #expect(question.scopes == [.occurrence, .future, .series])
            await changes.answer(question, scope)
            #expect(changes.failure == nil)
            #expect(try await fixture.starts("Stand-up") == expected, "\(scope)")
            let row = try #require(try await fixture.queued().first)
            switch scope {
            case .occurrence:
                #expect(row.body?.lines("RRULE") == ["RRULE:FREQ=WEEKLY;COUNT=4;BYDAY=TH"])
                #expect(row.body?.lines("DTSTART", at: 1) == ["DTSTART;TZID=Europe/Berlin:20270122T120000"])
            case .future:
                #expect(row.kind == OperationKind.calendarSplit.rawValue)
                #expect(row.created.first?.lines("RRULE") == ["RRULE:FREQ=WEEKLY;COUNT=3;BYDAY=FR"])
            case .series:
                #expect(row.body?.lines("RRULE") == ["RRULE:FREQ=WEEKLY;COUNT=4;BYDAY=FR"])
            }

            // Undone, it is one series again, and the queue has nothing new to create.
            fixture.shell.history.undo()
            let before = ["2027-01-14 10:00", "2027-01-21 10:00", "2027-01-28 10:00", "2027-02-04 10:00"]
            #expect(await eventually { try await fixture.starts("Stand-up") == before }, "\(scope)")
            #expect(try await fixture.mirror.store.calendarObjects(overlapping: 0..<4_000_000_000).count == 1)
            // And done again.
            fixture.shell.history.redo()
            #expect(await eventually { try await fixture.starts("Stand-up") == expected }, "\(scope)")
        }
    }

    @Test("the first date moves the series and says so; one changed before asks nothing")
    func firstAndChanged() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add(
            "a", Self.weekly, to: fixture.calendar,
            others: [
                [
                    "RECURRENCE-ID;TZID=Europe/Berlin:20270121T100000", "DTSTART;TZID=Europe/Berlin:20270121T150000",
                    "DTEND;TZID=Europe/Berlin:20270121T160000", "SUMMARY:Stand-up",
                ]
            ])
        let changes = fixture.changes()
        try await fixture.drag(
            "Stand-up", "2027-01-14 10:00", to: try fixture.grid.range("2027-01-14 11:00", "2027-01-14 12:00"),
            in: changes)
        let question = try #require(changes.question)
        #expect(question.scopes == [.series])
        let labels = CalendarGridLabels(calendar: fixture.grid.calendar, locale: Locale(identifier: "en_GB"))
        #expect(CalendarQuestionText(question, labels: labels).lines.contains { $0.contains("every date changes") })
        await changes.answer(question, nil)

        try await fixture.drag(
            "Stand-up", "2027-01-21 15:00", to: try fixture.grid.range("2027-01-21 16:00", "2027-01-21 17:00"),
            in: changes)
        #expect(changes.question == nil && changes.failure == nil)
        #expect(try await fixture.starts("Stand-up").contains("2027-01-21 16:00"))
    }

    @Test("a repetition that cannot follow offers this date, or says that it cannot be dragged")
    func cannotFollow() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add(
            "a", Self.hour + ["SUMMARY:Report", "RRULE:FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=10"],
            to: fixture.calendar)
        let changes = fixture.changes()
        try await fixture.drag(
            "Report", "2027-02-12 10:00", to: try fixture.grid.range("2027-02-15 10:00", "2027-02-15 11:00"),
            in: changes)
        #expect(changes.question?.scopes == [.occurrence])
        await changes.answer(try #require(changes.question), nil)

        let (entry, item) = try await fixture.event("Report", "2027-01-14 10:00")
        await changes.change(
            entry, item: item, to: try fixture.grid.range("2027-01-15 10:00", "2027-01-15 11:00"), isResize: false)
        #expect(changes.question == nil)
        #expect(changes.failure?.message.contains("repeats") == true)
        #expect(changes.placed([item]) == [item])
        #expect(try await fixture.rows().isEmpty)
    }

    // MARK: Undo, further

    @Test("undo keeps what somebody else changed, and gives up when they moved it")
    func undoAfterOthers() async throws {
        let fixture = try await CalendarEditingFixture()
        let store = fixture.mirror.store
        try await fixture.mirror.add("a", Self.hour + ["SUMMARY:Dentist"], to: fixture.calendar)
        let changes = fixture.changes()
        let target = try fixture.grid.range("2027-01-14 12:00", "2027-01-14 13:00")
        func arrives(_ lines: [String]) async throws {
            try await fixture.mirror.add("a", lines, to: fixture.calendar)
        }
        let moved = [
            "DTSTART;TZID=Europe/Berlin:20270114T120000", "DTEND;TZID=Europe/Berlin:20270114T130000",
        ]
        try await fixture.drag("Dentist", to: target, in: changes)
        try await arrives(moved + ["SUMMARY:Dentist", "LOCATION:Hartford", "SEQUENCE:1"])
        fixture.shell.history.undo()
        #expect(await eventually { try await fixture.starts("Dentist") == ["2027-01-14 10:00"] })
        #expect(try await fixture.stored("a").lines("LOCATION") == ["LOCATION:Hartford"])

        try await fixture.drag("Dentist", to: target, in: changes)
        try await arrives(["DTSTART:20270118T090000Z", "DTEND:20270118T100000Z", "SUMMARY:Dentist"])
        fixture.shell.history.undo()
        #expect(await waitUntil { changes.failure != nil })
        #expect(try await fixture.starts("Dentist") == ["2027-01-18 10:00"])
        _ = store
    }

    @Test("a split is not undone over what somebody else did to the later dates")
    func undoSplitAfterOthers() async throws {
        let fixture = try await CalendarEditingFixture()
        let store = fixture.mirror.store
        try await fixture.mirror.add("a", Self.weekly, to: fixture.calendar)
        let changes = fixture.changes()
        try await fixture.drag(
            "Stand-up", "2027-01-21 10:00", to: try fixture.grid.range("2027-01-22 12:00", "2027-01-22 13:00"),
            in: changes)
        await changes.answer(try #require(changes.question), .future)
        let later = try #require(
            try await store.calendarObjects(overlapping: 0..<4_000_000_000).first { $0.uid != "a" })
        let split = try await fixture.starts("Stand-up")

        var theirs = try ICalendar.parse(later.ics)
        let index = try #require(theirs.root.components.firstIndex { $0.name == "VEVENT" })
        theirs.root.components[index].setProperty("LOCATION", to: "Hartford")
        let write = try #require(
            CalendarObjectWrite(
                calendar: theirs, ics: String(decoding: theirs.serialize(), as: UTF8.self), href: later.href,
                etag: "\"2\"", ownAddresses: []))
        try await store.upsert(calendarObjects: [write], calendarId: fixture.calendar)

        fixture.shell.history.undo()
        #expect(await waitUntil { changes.failure != nil })
        #expect(changes.failure?.message.contains("later dates") == true)
        #expect(try await store.calendarObject(id: later.id)?.ics.contains("Hartford") == true)
        #expect(try await fixture.starts("Stand-up") == split)
        #expect(try await fixture.rows().count == 1)

        // It was not taken back, so there is nothing to do again.
        changes.failure = nil
        fixture.shell.history.redo()
        try await fixture.drag(
            "Stand-up", "2027-01-14 10:00", to: try fixture.grid.range("2027-01-14 11:00", "2027-01-14 12:00"),
            in: changes)
        #expect(changes.failure == nil)
    }

    @Test("a change is not made again over a time somebody else chose since")
    func redoAfterOthers() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add("a", Self.hour + ["SUMMARY:Dentist"], to: fixture.calendar)
        let changes = fixture.changes()
        try await fixture.drag(
            "Dentist", to: try fixture.grid.range("2027-01-14 12:00", "2027-01-14 13:00"), in: changes)
        fixture.shell.history.undo()
        #expect(await eventually { try await fixture.starts("Dentist") == ["2027-01-14 10:00"] })
        try await fixture.mirror.add(
            "a", ["DTSTART:20270118T090000Z", "DTEND:20270118T100000Z", "SUMMARY:Dentist"], to: fixture.calendar)
        fixture.shell.history.redo()
        #expect(await waitUntil { changes.failure != nil })
        #expect(try await fixture.starts("Dentist") == ["2027-01-18 10:00"])
    }

    @Test("beside mail a change is on mail's stack, and the calendar's stays empty")
    func stacks() async throws {
        let fixture = try await CalendarEditingFixture()
        let context = TriageContext(store: fixture.mirror.store)
        let navigation = NavigationState(store: fixture.mirror.store)
        context.navigation = navigation
        let shell = fixture.shell
        shell.history.mailUndoManager = context.actions.undoManager
        let router = MenuRouter(context: context, shell: shell)
        let window = UUID()
        try await fixture.mirror.add("a", Self.hour + ["SUMMARY:Dentist"], to: fixture.calendar)
        #expect(!router.canUndo)

        let beside = fixture.changes(besideMail: true)
        try await fixture.drag(
            "Dentist", to: try fixture.grid.range("2027-01-14 12:00", "2027-01-14 13:00"), in: beside)
        #expect(!shell.history.canUndo && router.canUndo)
        let notice = try #require(beside.notice)
        router.undo()
        #expect(router.canRedo)
        #expect(await eventually { try await fixture.starts("Dentist") == ["2027-01-14 10:00"] })
        router.redo()
        #expect(await eventually { try await fixture.starts("Dentist") == ["2027-01-14 12:00"] })
        // From the line under the day, which leaves nothing on mail's stack to undo twice.
        beside.undo(notice)
        #expect(!router.canUndo)
        #expect(await eventually { try await fixture.starts("Dentist") == ["2027-01-14 10:00"] })

        // With the calendar in front, its own.
        navigation.setShowingCalendar(true)
        shell.commands.windowChanged(window, isKey: true, isMain: true, calendar: shell.view)
        #expect(!router.canUndo)
        let full = fixture.changes()
        try await fixture.drag(
            "Dentist", to: try fixture.grid.range("2027-01-14 14:00", "2027-01-14 15:00"), in: full)
        #expect(router.canUndo)
        router.undo()
        #expect(await eventually { try await fixture.starts("Dentist") == ["2027-01-14 10:00"] })
        #expect(router.canRedo)
    }

    @Test("an event deleted in the meantime, and a login that is not running")
    func failures() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add("a", Self.hour + ["SUMMARY:Dentist"], to: fixture.calendar)
        let (entry, item) = try await fixture.event("Dentist")
        let target = try fixture.grid.range("2027-01-14 12:00", "2027-01-14 13:00")
        let changes = fixture.changes()
        let writer = fixture.shell.writer
        fixture.shell.writer = { _ in nil }
        await changes.change(entry, item: item, to: target, isResize: false)
        #expect(changes.failure?.message.contains("not ready") == true)
        fixture.shell.writer = writer
        changes.failure = nil
        try await fixture.mirror.store.deleteCalendarObjects(hrefs: ["a.ics"], calendarId: fixture.calendar)
        await changes.change(entry, item: item, to: target, isResize: false)
        #expect(changes.failure?.message.contains("any more") == true)
        #expect(changes.placed([item]) == [item])
    }

    @Test("the event stays where it was dropped until the mirror says something else")
    func placement() async throws {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add("a", Self.hour + ["SUMMARY:Dentist"], to: fixture.calendar)
        let (entry, old) = try await fixture.event("Dentist")
        let changes = fixture.changes()
        let target = try fixture.grid.range("2027-01-14 12:00", "2027-01-14 13:00")
        await changes.change(entry, item: old, to: target, isResize: false)
        // The snapshot is a moment behind the queue.
        #expect(changes.placed([old]).first?.range == target)
        let (_, new) = try await fixture.event("Dentist")
        changes.mirrorChanged([new])
        #expect(changes.placed([new]) == [new])
        // Somebody moves it back: that is not hidden by what was once drawn.
        #expect(changes.placed([old]) == [old])
    }

    // MARK: Words

    @Test("the question in words")
    func words() throws {
        let locale = Locale(identifier: "en_GB")
        #expect(
            CalendarQuestionText.emailed(["Luke"], locale: locale) == "Luke will be emailed, and asked to answer again."
        )
        #expect(CalendarQuestionText.emailed(["A", "B", "C", "D"], locale: locale).hasPrefix("A, B, C and D will"))
        #expect(
            CalendarQuestionText.emailed(["A", "B", "C", "D", "E"], locale: locale).hasPrefix("A, B, C and 2 others"))
        let grid = try GridFixture()
        let labels = CalendarGridLabels(calendar: grid.calendar, locale: locale)
        let now = try grid.date("2027-01-14")
        #expect(
            labels.short(try grid.range("2027-01-14 10:00", "2027-01-14 11:00"), now: now)
                == "Thu 14 Jan, 10:00 – 11:00")
        #expect(labels.short(try grid.range("2027-01-14", "2027-01-15", allDay: true), now: now) == "Thu 14 Jan")
        #expect(labels.short(try grid.range("2028-01-14", "2028-01-16", allDay: true), now: now).contains("2028"))
    }
}
