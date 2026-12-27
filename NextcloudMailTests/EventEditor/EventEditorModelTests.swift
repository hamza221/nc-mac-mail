// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

@Suite("Event editor: saving", .serialized)
@MainActor
struct EventEditorModelTests {
    /// Thursdays at 10:00 in Berlin, from today.
    static let weekly = [
        "DTSTART;TZID=Europe/Berlin:20270114T100000", "DTEND;TZID=Europe/Berlin:20270114T110000",
        "SUMMARY:Stand-up", "RRULE:FREQ=WEEKLY;BYDAY=TH", "X-KEPT:1",
    ]
    static let single = [
        "DTSTART;TZID=Europe/Berlin:20270114T100000", "DTEND;TZID=Europe/Berlin:20270114T110000",
        "SUMMARY:Tasting", "X-KEPT:1",
    ]
    static let third = "20270128T090000Z"
    static let guests = [
        "ORGANIZER:mailto:\(EventEditorFixture.me)",
        "ATTENDEE;CN=Sookie;PARTSTAT=ACCEPTED:mailto:sookie@example.invalid",
        "ATTENDEE;PARTSTAT=DECLINED:mailto:luke@example.invalid",
    ]
    static let invitation = [
        "ORGANIZER;CN=Sookie:mailto:sookie@example.invalid",
        "ATTENDEE;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:\(EventEditorFixture.me)",
        "ATTENDEE;PARTSTAT=ACCEPTED:mailto:luke@example.invalid",
    ]

    // MARK: - New

    @Test func aNewEventStartsAtTheNextFullHour() async throws {
        let fixture = try await EventEditorFixture()
        let model = try await fixture.new()
        #expect(model.calendarId == fixture.inn)
        #expect(!model.hasChanges)
        #expect(model.canSave)
        model.draft.title = "Menu tasting"
        await model.save(.occurrence)
        let row = try #require(try await fixture.objects(in: fixture.inn).first)
        let object = try ICalendar.parse(row.ics)
        let event = try #require(object.events.first)
        #expect(event.component.property("DTSTART")?.serializedLine == "DTSTART;TZID=Europe/Berlin:20270114T110000")
        #expect(event.component.property("DTEND")?.serializedLine == "DTEND;TZID=Europe/Berlin:20270114T120000")
        #expect(event.summary == "Menu tasting")
        #expect(event.status == "CONFIRMED")
        #expect(event.component.keyword("TRANSP") == "OPAQUE")
        #expect(event.component.alarms.isEmpty)
        // The zone travels along.
        #expect(object.timezones.compactMap { $0.property("TZID")?.rawValue } == ["Europe/Berlin"])
        #expect(try await fixture.queued().map(\.kind) == [OperationKind.calendarCreate.rawValue])
    }

    @Test func aSeedFillsWhatItKnows() async throws {
        let fixture = try await EventEditorFixture()
        let grid = try GridFixture()
        var seed = EventSeed()
        seed.start = try grid.date("2027-03-01 00:00")
        seed.end = try grid.date("2027-03-03 00:00")
        seed.isAllDay = true
        seed.title = "Fair"
        seed.location = "Square"
        seed.notes = "Bring chairs"
        seed.calendarId = fixture.home
        seed.attendees = [
            .init(email: "Sookie@example.invalid", name: "Sookie"), .init(email: "sookie@example.invalid"),
            .init(email: EventEditorFixture.me),
        ]
        let model = try await fixture.new(seed)
        // Nothing typed yet, so closing asks nothing.
        #expect(!model.hasChanges)
        await model.save(.occurrence)
        let event = try await fixture.event(in: fixture.home)
        #expect(event.component.property("DTSTART")?.serializedLine == "DTSTART;VALUE=DATE:20270301")
        #expect(event.component.property("DTEND")?.serializedLine == "DTEND;VALUE=DATE:20270303")
        #expect(event.location == "Square" && event.eventDescription == "Bring chairs")
        // One guest, once and without the user, and somebody who invites them.
        #expect(event.attendees.map(\.uri) == ["mailto:Sookie@example.invalid"])
        #expect(event.organizer?.uri == "mailto:" + EventEditorFixture.me)
    }

    @Test func aSeedsObjectKeepsEveryLineAndUpdatesItself() async throws {
        let fixture = try await EventEditorFixture()
        let component = try EventDraftTests.component(EventDraftTests.lines.filter { !$0.hasPrefix("RRULE") })
        var object = ICalendar()
        object.root.components = [component]
        var seed = EventSeed()
        seed.ics = object.text
        await (try await fixture.new(seed)).save(.occurrence)
        let row = try #require(try await fixture.objects(in: fixture.inn).first)
        #expect(try ICalendar.parse(row.ics).events.first?.component == component)
        let again = try await fixture.new(seed)
        again.draft.title = "Second"
        await again.save(.occurrence)
        let rows = try await fixture.objects(in: fixture.inn)
        #expect(rows.map(\.summary) == ["Second"])
        seed.ics = "BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n"
        #expect(try await EventEditorModel.new(seed, day: fixture.shell.clock.today, services: fixture.services) == nil)
    }

    @Test func aMessageIsLinkedForThoseWhoCanOpenIt() async throws {
        let mirror = try await TriageMirror.seed()
        let account = try #require(mirror.accounts.first)
        try await mirror.addMessages(count: 1, account: account)
        #expect(
            EventMessageLink.web(
                for: "ncmail://open/%3Ca%2Fb%40x%3E", server: try #require(URL(string: "https://cloud.example.com")))?
                .absoluteString == "https://cloud.example.com/index.php/apps/mail/open/%3Ca%2Fb%40x%3E")
        // Read back in either spelling, and from the user's own server only.
        func header(_ link: String) -> String? {
            var event = ICalComponent(name: "VEVENT")
            event.addProperty(DirectoryProperty(name: "URL", value: link))
            return EventMessageLink.messageId(in: event, ownHosts: ["x.invalid"])
        }
        #expect(header("ncmail://open/%3Ca%2Fb%40x%3E") == "<a/b@x>")
        #expect(header("https://x.invalid/index.php/apps/mail/open/%3Ca%2Fb%40x%3E") == "<a/b@x>")
        #expect(header("https://other.invalid/index.php/apps/mail/open/%3Ca%2Fb%40x%3E") == nil)
    }

    @Test func aCalendarsReminderGoesAlong() async throws {
        let fixture = try await EventEditorFixture()
        let login = fixture.mirror.logins[0].id
        func give(_ id: Int64, _ timed: Int?, _ allDay: Int?) async throws {
            var row = try #require(try await fixture.store.calendar(id: id))
            row.defaultAlarmPartDay = timed
            row.defaultAlarmFullDay = allDay
            _ = try await fixture.store.upsert(calendar: row)
        }
        try await give(fixture.inn, -900, -54_000)
        try await give(fixture.home, -300, nil)
        // The server does not know the feature.
        #expect(try await fixture.new().draft.reminders.isEmpty)
        for (version, count) in [("33.0.12", 0), ("34.0.0", 1)] {
            try await fixture.store.save(
                serverSnapshot: ServerSnapshotRecord(
                    loginId: login, serverVersion: version, apps: ["calendar"], checkedAt: 0))
            #expect(try await fixture.new().draft.reminders.count == count)
        }
        let model = try await fixture.new()
        #expect(model.draft.reminders.map(\.secondsFromStart) == [-900])
        #expect(!model.hasChanges)
        model.setAllDay(true)
        #expect(model.draft.reminders.map(\.secondsFromStart) == [-54_000])
        model.setCalendar(fixture.home)
        #expect(model.draft.reminders.isEmpty)
        model.setAllDay(false)
        #expect(model.draft.reminders.map(\.secondsFromStart) == [-300])
        model.addReminder(seconds: 0)
        model.setCalendar(fixture.inn)
        #expect(Set(model.draft.reminders.map(\.secondsFromStart)) == [-900, 0])

        // One that exists only has its own exchanged.
        let id = try await fixture.mirror.add("a", Self.single, to: fixture.inn)
        let existing = try await fixture.open(id)
        existing.setCalendar(fixture.home)
        #expect(existing.draft.reminders.isEmpty)
    }

    // MARK: - Scopes

    @Test func aSingleEventKeepsItsOtherLines() async throws {
        let fixture = try await EventEditorFixture()
        let id = try await fixture.mirror.add("a", Self.single, to: fixture.inn)
        let model = try await fixture.open(id)
        #expect(model.scopes == [.occurrence])
        #expect(!model.canSave)
        model.draft.location = "Kitchen"
        await model.save(.occurrence)
        let lines = try #require(try await fixture.object(id).events.first).component.lineTexts
        #expect(lines.filter { Self.single.contains($0) } == Self.single)
        #expect(lines.contains("LOCATION:Kitchen"))
    }

    @Test func eachScopeOfASeries() async throws {
        for (scope, titles) in [
            (ICalScope.occurrence, ["Stand-up", "Stand-up", "Changed", "Stand-up"]),
            (.future, ["Stand-up", "Stand-up", "Changed", "Changed"]),
            (.series, ["Changed", "Changed", "Changed", "Changed"]),
        ] {
            let fixture = try await EventEditorFixture()
            let id = try await fixture.mirror.add("a", Self.weekly, to: fixture.inn)
            let model = try await fixture.open(id, at: Self.third)
            #expect(model.scopes == [.series, .future, .occurrence])
            #expect(model.draft.times.start == (try EventEditorFixture.reading("2027-01-28 10:00")))
            model.draft.title = "Changed"
            await model.save(scope)
            #expect(model.failure == nil)
            let snapshot = try await fixture.mirror.snapshot("2027-01-11 00:00", "2027-02-08 00:00")
            #expect(snapshot.items.sorted { $0.start < $1.start }.map(\.title) == titles)
            for row in try await fixture.objects(in: fixture.inn) {
                #expect(row.ics.contains("X-KEPT:1") && row.ics.contains("BEGIN:VTIMEZONE"))
            }
        }
    }

    @Test func theFirstDateIsTheSeriesAndAChangedOneIsItself() async throws {
        let fixture = try await EventEditorFixture()
        let id = try await fixture.mirror.add(
            "a", Self.weekly, to: fixture.inn,
            others: [["RECURRENCE-ID:\(Self.third)", "DTSTART:20270128T120000Z", "SUMMARY:Late"]])
        let first = try await fixture.open(id)
        #expect(first.scopes == [.series])
        #expect(first.canChangeCalendar && first.canChangeRepetition && !first.canChangeAllDay)
        // Without its repetition it is one event, which may be all-day.
        first.draft.repetition.setFrequency(.never, times: first.draft.times)
        #expect(first.canChangeAllDay)
        let changed = try await fixture.open(id, at: Self.third)
        #expect(changed.scopes == [.occurrence] && changed.deletionScopes == [.occurrence])
        #expect(changed.isOverride && !changed.canChangeCalendar && !changed.canChangeRepetition)
        let later = try await fixture.open(id, at: "20270121T090000Z")
        #expect(!later.canChangeCalendar && !later.canChangeAllDay)
        // A new rule can only begin here.
        later.draft.repetition.change { $0.interval = 2 }
        #expect(later.scopes == [.future])
        #expect(later.deletionScopes == [.series, .future, .occurrence])
    }

    @Test func movingTheFirstDateMovesTheRule() async throws {
        let fixture = try await EventEditorFixture()
        let id = try await fixture.mirror.add("a", Self.weekly, to: fixture.inn)
        let model = try await fixture.open(id)
        let friday = try EventEditorFixture.reading("2027-01-15 10:00")
        model.changeTimes { $0.setStart(friday) }
        #expect(model.draft.repetition.options.weekdays == [.friday])
        await model.save(.series)
        let items = try await fixture.mirror.snapshot("2027-01-11 00:00", "2027-02-01 00:00").items
        #expect(items.count == 3)
        #expect(items.allSatisfy { fixture.shell.clock.calendar.component(.weekday, from: $0.start) == 6 })
    }

    @Test func thisAndFutureFollowsItsNewDay() async throws {
        let fixture = try await EventEditorFixture()
        let id = try await fixture.mirror.add("a", Self.weekly, to: fixture.inn)
        let model = try await fixture.open(id, at: Self.third)
        let friday = try EventEditorFixture.reading("2027-01-29 10:00")
        model.changeTimes { $0.setStart(friday) }
        // Until it is saved for later dates too, the rule is the series'.
        #expect(model.scopes == [.series, .future, .occurrence])
        await model.save(.future)
        let days = try await fixture.mirror.snapshot("2027-01-11 00:00", "2027-02-14 00:00").items
            .map { fixture.shell.clock.day(of: $0.start).day }.sorted()
        #expect(days == [5, 12, 14, 21, 29])
    }

    @Test func theSeriesKeepsItsTimeAndSaysSo() async throws {
        let fixture = try await EventEditorFixture()
        let id = try await fixture.mirror.add("a", Self.weekly, to: fixture.inn)
        let model = try await fixture.open(id, at: Self.third)
        let noon = try EventEditorFixture.reading("2027-01-28 12:00")
        model.changeTimes { $0.setStart(noon) }
        model.draft.title = "Changed"
        await model.save(.series)
        #expect(model.question == .seriesTime)
        #expect(try await fixture.queued().isEmpty)
        await model.agreeToSeriesTime()
        let component = try #require(try await fixture.object(id).events.first).component
        #expect(component.property("DTSTART")?.serializedLine == Self.weekly[0])
        #expect(component.text("SUMMARY") == "Changed")
    }

    @Test func aKeyAsksWhereItCouldMeanSeveralThings() async throws {
        let fixture = try await EventEditorFixture()
        let id = try await fixture.mirror.add("a", Self.weekly, to: fixture.inn)
        let model = try await fixture.open(id, at: Self.third)
        model.saveOrAsk()
        #expect(model.question == nil)
        model.draft.title = "Changed"
        model.saveOrAsk()
        #expect(model.question == .scope)
        model.goOn()
        let first = try await fixture.open(id)
        first.draft.title = "Changed"
        first.saveOrAsk()
        await first.settle()
        #expect(try await fixture.queued().count == 1)
    }

    // MARK: - Calendars

    @Test func anotherCalendarIsAMove() async throws {
        let fixture = try await EventEditorFixture()
        let id = try await fixture.mirror.add("a", Self.single, to: fixture.inn)
        let model = try await fixture.open(id)
        model.setCalendar(fixture.home)
        #expect(model.hasChanges && model.audience == nil)
        await model.save(.occurrence)
        #expect(try await fixture.record(id).calendarId == fixture.home)
        #expect(try await fixture.queued().map(\.kind) == [OperationKind.calendarMove.rawValue])
        let again = try await fixture.open(id)
        again.draft.title = "Both"
        again.setCalendar(fixture.inn)
        await again.save(.occurrence)
        #expect(try await fixture.record(id).calendarId == fixture.inn)
        #expect(try await fixture.record(id).summary == "Both")
    }

    @Test func anEventWithAttendeesStaysInItsLogin() async throws {
        let fixture = try await EventEditorFixture(logins: ["lorelai", "rory"])
        let yale = try await fixture.mirror.calendar("Yale", login: 1)
        let locked = try await fixture.mirror.calendar("Holidays", login: 1) { $0.isWritable = false }
        try await fixture.settleCatalog()
        let alone = try await fixture.open(try await fixture.mirror.add("a", Self.single, to: fixture.inn))
        #expect(alone.groups.map(\.calendars.count) == [2, 2])
        alone.setCalendar(locked)
        #expect(alone.calendarId == fixture.inn)
        alone.setCalendar(yale)
        await alone.save(.occurrence)
        #expect(try await fixture.objects(in: fixture.inn).isEmpty)
        #expect(try await fixture.objects(in: yale).count == 1)

        let meeting = try await fixture.open(
            try await fixture.mirror.add("b", Self.single + Self.guests, to: fixture.inn))
        meeting.setCalendar(yale)
        #expect(meeting.calendarId == fixture.inn)
        meeting.setCalendar(fixture.home)
        #expect(meeting.calendarId == fixture.home)
    }

    // MARK: - Permissions

    @Test func aReadOnlyCalendarIsForReading() async throws {
        let fixture = try await EventEditorFixture()
        let shared = try await fixture.mirror.calendar("Shared") { $0.isWritable = false }
        try await fixture.settleCatalog()
        let model = try await fixture.open(try await fixture.mirror.add("a", Self.weekly, to: shared))
        #expect(!model.canEdit && !model.canChangeCalendar && !model.canChangeAllDay && !model.canChangeRepetition)
        #expect(model.scopes.isEmpty && model.deletionScopes.isEmpty)
        model.draft.title = "No"
        #expect(!model.canSave)
        // A copy goes where it can.
        let copy = try #require(model.duplicate())
        #expect(copy.isNew && copy.calendarId == fixture.inn)
        await copy.save(.occurrence)
        let row = try #require(try await fixture.objects(in: fixture.inn).first)
        #expect(row.uid != "a" && !row.ics.contains("FREQ=WEEKLY") && row.ics.contains("X-KEPT:1"))
    }

    @Test func anAttendeeChangesWhatIsTheirs() async throws {
        let fixture = try await EventEditorFixture()
        let id = try await fixture.mirror.add("a", Self.weekly + Self.invitation, to: fixture.inn)
        let model = try await fixture.open(id, at: Self.third)
        #expect(model.isSomebodyElses && model.ownAttendee?.answer == .needsAction)
        #expect(model.canEdit && !model.canEditInvitation && !model.canChangeRepetition && !model.canChangeAllDay)
        #expect(model.scopes == [.series] && model.deletionScopes == [.series])
        #expect(model.deletionAudience.map(\.displayName) == ["Sookie"])
        model.addReminder(seconds: -600)
        model.draft.notes = "Ask about flour"
        // Nobody hears of it.
        #expect(model.audience == nil)
        await model.save(.series)
        let event = try #require(try await fixture.object(id).events.first)
        #expect(event.component.alarms.count == 1 && event.eventDescription == "Ask about flour")
        #expect(event.component.lineTexts.filter(Self.invitation.contains) == Self.invitation)
    }

    @Test func answeringIsForTheSeriesOrTheChangedDate() async throws {
        let fixture = try await EventEditorFixture()
        let id = try await fixture.mirror.add(
            "a", Self.weekly + Self.invitation, to: fixture.inn,
            others: [["RECURRENCE-ID:\(Self.third)", "DTSTART:20270128T120000Z", "SUMMARY:Late"] + Self.invitation])
        func answers() async throws -> [ICalPartstat?] {
            try await fixture.object(id).events.map { $0.attendee(matching: EventEditorFixture.me)?.partstat }
        }
        let changed = try await fixture.open(id, at: Self.third)
        await changed.answer(.declined)
        #expect(changed.failure == nil)
        #expect(try await answers() == [.needsAction, .declined])
        #expect(changed.ownAttendee?.answer == .declined)
        let series = try await fixture.open(id)
        series.draft.notes = "Unsaved"
        await series.answer(.accepted)
        #expect(try await answers().first == .needsAction)
        series.draft = series.original
        await series.answer(.accepted)
        #expect(try await answers().first == .accepted)
        #expect(!series.hasChanges)
    }

    @Test func theOrganizerIsToldWhoHears() async throws {
        let fixture = try await EventEditorFixture()
        let model = try await fixture.open(
            try await fixture.mirror.add("a", Self.single + Self.guests, to: fixture.inn))
        #expect(!model.isSomebodyElses)
        #expect(model.audience == nil)
        model.draft.color = "teal"
        model.addReminder(seconds: 0)
        #expect(model.audience == nil)
        model.draft.title = "New"
        #expect(model.audience?.people.map(\.displayName) == ["Sookie", "luke@example.invalid"])
        #expect(model.audience?.isAskedAgain == false)
        model.changeTimes { $0.setStart($0.start.addingTimeInterval(3_600)) }
        #expect(model.audience?.isAskedAgain == true)
        let text = EventEditorText(calendar: fixture.shell.clock.calendar, locale: Locale(identifier: "en_GB"))
        #expect(
            text.told(try #require(model.audience).people, isAskedAgain: true)
                == "Sookie and luke@example.invalid will get an email and be asked to answer again.")
        #expect(text.names(["a", "b", "c", "d", "e"]) == "a, b, c and 2 more")
        #expect(model.deletionAudience.count == 2)
    }

    // MARK: - Attachments

    @Test func filesAreSharedOnlyWhenAsked() async throws {
        let fixture = try await EventEditorFixture()
        let id = try await fixture.mirror.add("a", Self.single + Self.guests, to: fixture.inn)
        let model = try await fixture.open(id)
        let file = FilesEntry(
            path: "/Menus/spring.pdf", name: "spring.pdf", isFolder: false, mime: "application/pdf", fileId: 12)
        model.attach([file, file])
        #expect(model.failure == "“spring.pdf” is attached already.")
        await model.save(.occurrence)
        #expect(
            model.question == .access(files: ["spring.pdf"], people: ["Sookie", "luke@example.invalid"]))
        // There is no connection to share with, and nothing is saved by halves.
        await model.answerAccess(share: true)
        #expect(model.failure == FilesActionError.unavailable.message)
        #expect(try await fixture.queued().isEmpty)
        await model.save(.occurrence)
        await model.answerAccess(share: false)
        let event = try await fixture.event(in: fixture.inn)
        let line = event.component.property("ATTACH")?.serializedLine
        #expect(
            line
                == "ATTACH;FMTTYPE=application/pdf;FILENAME=/Menus/spring.pdf;X-NC-FILE-ID=12;X-NC-HAS-PREVIEW=false:https://cloud0.example.invalid/index.php/f/12"
        )
    }

    // MARK: - Deleting and the menu

    @Test func deletingEachScope() async throws {
        for (scope, count) in [(ICalScope.occurrence, 3), (.future, 2), (.series, 0)] {
            let fixture = try await EventEditorFixture()
            let id = try await fixture.mirror.add("a", Self.weekly, to: fixture.inn)
            let model = try await fixture.open(id, at: Self.third)
            model.askToDelete(scope)
            #expect(model.question == .delete(scope))
            #expect(try await fixture.queued().isEmpty)
            await model.delete(scope)
            let items = try await fixture.mirror.snapshot("2027-01-11 00:00", "2027-02-08 00:00").items
            #expect(items.count == count)
        }
    }

    @Test func theLinkIsTheWebClients() async throws {
        let fixture = try await EventEditorFixture()
        let id = try await fixture.mirror.add("a/b", Self.weekly, to: fixture.inn)
        #expect(try await fixture.open(id, at: Self.third).link == nil)
        try await fixture.store.save(
            serverSnapshot: ServerSnapshotRecord(
                loginId: fixture.mirror.logins[0].id, serverVersion: "34.0.0", apps: ["calendar"], checkedAt: 0))
        #expect(
            try await fixture.open(id, at: Self.third).link?.absoluteString
                == "https://cloud0.example.invalid/index.php/apps/calendar/object/a%2Fb/1801126800")
        let single = try await fixture.mirror.add("c", Self.single, to: fixture.inn)
        let model = try await fixture.open(single)
        #expect(model.link?.absoluteString == "https://cloud0.example.invalid/index.php/apps/calendar/object/c")
        #expect(model.export?.name == "Tasting.ics")
        #expect(model.export?.data == Data(try await fixture.record(single).ics.utf8))
    }

    @Test func aSuggestionDoesNotOverwriteTheUser() async throws {
        let fixture = try await EventEditorFixture()
        var seed = EventSeed()
        seed.title = "Re: Menu"
        let model = try await fixture.new(seed)
        model.draft.notes = "Mine"
        model.suggest(title: "Menu tasting", notes: "Theirs")
        #expect(model.draft.title == "Menu tasting" && model.draft.notes == "Mine")
        model.suggest(title: "Better", notes: nil)
        #expect(model.draft.title == "Better")
        model.draft.title = "Typed"
        model.suggest(title: "Late", notes: nil)
        #expect(model.draft.title == "Typed")
    }

    @Test func placesComeFromContacts() async throws {
        let card = """
            BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Luke Danes\r\nADR;TYPE=WORK:;;1 Main St\\, Corner;Stars Hollow;CT;06001;USA\r
            END:VCARD\r\n
            """
        let places = EventPlaces()
        let found = await EventPlaces.places(in: [
            ("Luke Danes", card), ("Luke Danes", card), ("Nobody", "BEGIN:VCARD\r\nFN:x\r\nEND:VCARD\r\n"),
        ])
        #expect(found.map(\.address) == ["1 Main St, Corner, 06001 Stars Hollow, CT, USA"])
        #expect(places.matching("luke").isEmpty)
    }
}

/// Closing, opening something else, and two versions of one event.
@Suite("Event editor: sessions and conflicts", .serialized)
@MainActor
struct EventEditorCenterTests {
    private typealias Events = EventEditorModelTests

    private func open(_ fixture: EventEditorFixture, _ id: Int64) async throws -> EventEditorModel {
        fixture.center.edit(.existing(objectId: id, recurrenceID: ICalRecurrenceID(rawValue: "20270114T090000Z")))
        await fixture.center.settle()
        return try #require(fixture.center.session?.model)
    }

    @Test func itOpensBesideTheMessageOrInTheCalendar() async throws {
        let fixture = try await EventEditorFixture()
        let id = try await fixture.mirror.add("a", Events.single, to: fixture.inn)
        #expect(!fixture.shell.isAgendaOpen)
        let model = try await open(fixture, id)
        #expect(fixture.center.session?.place == .panel)
        #expect(fixture.shell.isAgendaOpen)
        #expect(!model.isEditing)
        // The calendar in front takes it, on the day of the event.
        let view = fixture.shell.view
        view.show(CivilDay(year: 2027, month: 5, day: 1))
        fixture.shell.commands.windowChanged(UUID(), isKey: true, isMain: true, calendar: view)
        fixture.center.edit(.new(EventSeed()))
        await fixture.center.settle()
        #expect(fixture.center.quickSession(at: .calendar(ObjectIdentifier(view)))?.model.isNew == true)
        #expect(view.date == (try GridFixture().date("2027-05-01 00:00")))
        fixture.center.showAllDetails()
        #expect(fixture.center.fullSession(in: view) != nil)
        #expect(fixture.center.quickSession(at: .calendar(ObjectIdentifier(view))) == nil)
    }

    @Test func theOptionSkipsTheQuickEditorAndIsKept() async throws {
        let fixture = try await EventEditorFixture()
        fixture.center.setSkipsQuickEditor(true)
        fixture.center.edit(.new(EventSeed()))
        await fixture.center.settle()
        #expect(fixture.center.session?.size == .full)
        #expect(
            await waitUntilAsync {
                (try? await fixture.store.metaValue(forKey: EventEditorCenter.skipsQuickEditorKey)) == "1"
            })
        let next = EventEditorCenter(shell: fixture.shell, mirror: fixture.store)
        await next.load()
        #expect(next.skipsQuickEditor)
    }

    @Test func closingWithChangesAsks() async throws {
        let fixture = try await EventEditorFixture()
        let first = try await fixture.mirror.add("a", Events.single, to: fixture.inn)
        let second = try await fixture.mirror.add("b", Events.single, to: fixture.inn)
        let model = try await open(fixture, first)
        #expect(fixture.center.requestClose())
        #expect(fixture.center.session == nil)

        let changed = try await open(fixture, first)
        changed.draft.title = "Changed"
        #expect(!fixture.center.requestClose())
        #expect(changed.question == .discard)
        changed.goOn()
        // Another event waits for the answer.
        fixture.center.edit(.existing(objectId: second, recurrenceID: ICalRecurrenceID(rawValue: "20270114T090000Z")))
        #expect(fixture.center.session?.id == changed.id)
        changed.discard()
        await fixture.center.settle()
        #expect(fixture.center.session?.model.opened?.record.id == second)
        #expect(try await fixture.queued().isEmpty)
        #expect(model.id != changed.id)

        // Quitting too.
        fixture.center.session?.model.draft.title = "Changed"
        var hasQuit = false
        #expect(!fixture.center.mayQuit { hasQuit = true })
        fixture.center.session?.model.discard()
        #expect(hasQuit)
        #expect(fixture.center.mayQuit {})
    }

    @Test func aClosedWindowGivesItsChangesToTheMainOne() async throws {
        let fixture = try await EventEditorFixture()
        let window = CalendarViewState(clock: fixture.shell.clock)
        for hasChanges in [false, true] {
            fixture.center.open(.new(EventSeed()), at: .calendar(ObjectIdentifier(window)))
            await fixture.center.settle()
            if hasChanges { fixture.center.session?.model.draft.title = "Typed" }
            fixture.center.windowClosed(window)
            #expect((fixture.center.session != nil) == hasChanges)
        }
        #expect(fixture.center.fullSession(in: fixture.shell.view)?.model.draft.title == "Typed")
        #expect(fixture.center.fullSession(in: window) == nil)
    }

    @Test func savingClosesAndDuplicatingOpensTheCopy() async throws {
        let fixture = try await EventEditorFixture()
        let id = try await fixture.mirror.add("a", Events.single + Events.guests, to: fixture.inn)
        _ = try await open(fixture, id)
        fixture.center.duplicate()
        let copy = try #require(fixture.center.session?.model)
        #expect(copy.isNew && copy.draft.title == "Tasting")
        #expect(copy.draft.people.allSatisfy { $0.answer == .needsAction })
        await copy.save(.occurrence)
        #expect(fixture.center.session == nil)
        #expect(try await fixture.objects(in: fixture.inn).count == 2)
    }

    @Test func aMissingEventIsSaid() async throws {
        let fixture = try await EventEditorFixture()
        fixture.center.edit(.existing(objectId: 4_711, recurrenceID: ICalRecurrenceID(rawValue: "20270114T090000Z")))
        await fixture.center.settle()
        #expect(fixture.center.session == nil && fixture.center.isMissing)
    }

    /// The event as somebody else changed it, written the way sync writes it.
    private func change(_ fixture: EventEditorFixture, _ lines: [String]) async throws {
        try await fixture.mirror.add("a", lines, to: fixture.inn)
    }

    @Test func aNewerVersionShowsUnlessTheUserIsTyping() async throws {
        let fixture = try await EventEditorFixture()
        let id = try await fixture.mirror.add("a", Events.single, to: fixture.inn)
        let model = try await open(fixture, id)
        try await change(fixture, Events.single + ["LOCATION:Kitchen"])
        #expect(await waitUntil { model.draft.location == "Kitchen" })
        model.draft.title = "Typed"
        try await change(fixture, Events.single + ["LOCATION:Library"])
        await model.save(.occurrence)
        // Only the time asks; the rest is joined.
        #expect(fixture.center.session == nil)
        let event = try #require(try await fixture.object(id).events.first)
        #expect(event.summary == "Typed" && event.location == "Library")
    }

    @Test func bothTimesAreShownToChooseFrom() async throws {
        for keepsMine in [true, false] {
            let fixture = try await EventEditorFixture()
            let id = try await fixture.mirror.add("a", Events.single, to: fixture.inn)
            let model = try await open(fixture, id)
            let noon = try EventEditorFixture.reading("2027-01-14 12:00")
            model.changeTimes { $0.setStart(noon) }
            try await change(
                fixture,
                [
                    "DTSTART;TZID=Europe/Berlin:20270115T100000", "DTEND;TZID=Europe/Berlin:20270115T110000",
                    "SUMMARY:Tasting", "LOCATION:Kitchen", "X-KEPT:1",
                ])
            await model.save(.occurrence)
            let conflict = try #require(model.conflict)
            let text = EventEditorText(calendar: fixture.shell.clock.calendar, locale: Locale(identifier: "en_GB"))
            #expect(conflict.differences(text).map(\.label) == ["Time", "Location"])
            #expect(try await fixture.queued().isEmpty)
            if keepsMine { await model.keepMine() } else { await model.useTheirs() }
            let component = try #require(try await fixture.object(id).events.first).component
            #expect(component.text("LOCATION") == "Kitchen")
            #expect(
                component.property("DTSTART")?.rawValue == (keepsMine ? "20270114T120000" : "20270115T100000"))
            #expect(
                component.property("DTEND")?.rawValue == (keepsMine ? "20270114T130000" : "20270115T110000"))
            #expect((fixture.center.session == nil) == keepsMine)
        }
    }

    @Test func aDeletedEventCanBeMadeAgain() async throws {
        let fixture = try await EventEditorFixture()
        let id = try await fixture.mirror.add("a", Events.single, to: fixture.inn)
        let model = try await open(fixture, id)
        model.draft.title = "Kept"
        try await fixture.store.deleteCalendarObjects(hrefs: ["a.ics"], calendarId: fixture.inn)
        await model.save(.occurrence)
        #expect(model.conflict?.kind == .deleted)
        await model.keepMine()
        let rows = try await fixture.objects(in: fixture.inn)
        #expect(rows.map(\.summary) == ["Kept"])
        #expect(rows.first?.uid != "a")
    }
}

/// `waitUntil` for a condition that has to be awaited.
@MainActor
private func waitUntilAsync(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<200 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}
