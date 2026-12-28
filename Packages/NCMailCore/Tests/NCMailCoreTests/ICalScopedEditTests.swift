// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailFixtures
import Testing

@testable import NCMailCore

@Suite("Scoped edits of a series")
struct ICalScopedEditTests {
    private static let now = Date(timeIntervalSince1970: 1_798_000_000)
    private static let stamp = "20261223T042640Z"
    private static let berlin = [DirectoryParameter(name: "TZID", values: ["Europe/Berlin"])]

    private static func fixture(_ name: String) throws -> ICalendar {
        try ICalendar.parse(try FixtureBytes.data(name + ".ics"))
    }

    private static func object(_ lines: String...) throws -> ICalendar {
        let body =
            ["BEGIN:VCALENDAR", "VERSION:2.0", "BEGIN:VEVENT", "UID:u"] + lines + ["END:VEVENT", "END:VCALENDAR"]
        return try ICalendar.parse(body.joined(separator: "\r\n"))
    }

    private static func expand(_ calendar: ICalendar, _ from: String, _ to: String) throws -> [ICalOccurrence] {
        calendar.occurrences(in: try Moment.date(from)..<Moment.date(to), displayZone: .gmt).occurrences
    }

    private static func starts(_ calendar: ICalendar, _ from: String, _ to: String) throws -> [String] {
        try expand(calendar, from, to).map { Moment.text($0.start) }
    }

    private static func updated(_ edit: ICalEdit) throws -> ICalendar {
        guard case .updated(let calendar) = edit else {
            throw EditShape.unexpected
        }
        return calendar
    }

    private static func split(_ edit: ICalEdit) throws -> (original: ICalendar, future: ICalendar) {
        guard case .split(let original, let future) = edit else { throw EditShape.unexpected }
        return (original, future)
    }

    private enum EditShape: Error { case unexpected }

    /// The lines one version has and the other has not, in both directions.
    private static func difference(_ old: ICalendar, _ new: ICalendar) -> (gone: [String], added: [String]) {
        let changes = new.root.lines().difference(from: old.root.lines())
        var gone: [String] = []
        var added: [String] = []
        for change in changes {
            switch change {
            case .remove(_, let line, _): gone.append(line)
            case .insert(_, let line, _): added.append(line)
            }
        }
        return (gone, added)
    }

    // MARK: - replaceEvent

    @Test func anOverrideIsNotWrittenOverItsSeries() throws {
        var calendar = try Self.fixture("ical-series-override-moved-inside")
        var override = try #require(calendar.events.last)
        override.component.setProperty("SUMMARY", to: "Moved")
        // The object has this slot in UTC; another client may hand it over in local time.
        override.component.setProperty("RECURRENCE-ID", to: "20270113T100000", parameters: Self.berlin)
        calendar.replaceEvent(override)
        #expect(calendar.events.map(\.summary) == ["override-moved-inside", "Moved"])

        var other = override
        other.component.setProperty("RECURRENCE-ID", to: "20270118T100000", parameters: Self.berlin)
        calendar.replaceEvent(other)
        #expect(calendar.events.count == 3)
        #expect(calendar.events.first?.recurrence != nil)
    }

    // MARK: - Scopes

    /// An attendee answers for one date. Nothing about the series may change, not even that it has
    /// the date.
    @Test func aDetachedDateSaysWhatTheSeriesSaysThere() throws {
        let series = try Self.object(
            "SUMMARY:S", "DTSTART;TZID=Europe/Berlin:20270104T100000", "DURATION:PT1H", "RRULE:FREQ=WEEKLY;COUNT=4",
            "EXDATE;TZID=Europe/Berlin:20270118T100000", "SEQUENCE:3")
        for text in ["20270104T090000Z", "20270111T090000Z"] {
            let id = ICalRecurrenceID(rawValue: text)
            let detached = try #require(series.detaching(id))
            #expect(
                try Self.starts(detached, "20270101T000000Z", "20270301T000000Z")
                    == Self.starts(series, "20270101T000000Z", "20270301T000000Z"))
            let own = try #require(detached.root.components("VEVENT").last)
            #expect(own.property("RRULE") == nil && own.property("EXDATE") == nil)
            #expect(ICalEvent(component: own).sequence == 3)
            #expect(detached.recurrenceID(of: own) == id)
            #expect(detached.recurrenceID(of: try #require(detached.root.components("VEVENT").first)) == nil)
            #expect(detached.detaching(id) == detached)
        }
        // Deleted, and never there.
        #expect(series.detaching(ICalRecurrenceID(rawValue: "20270118T090000Z")) == nil)
        #expect(series.detaching(ICalRecurrenceID(rawValue: "20270112T090000Z")) == nil)
    }

    @Test func offersTheWebsScopes() throws {
        let calendar = try Self.fixture("ical-series-override-moved-outside")
        let first = ICalRecurrenceID(rawValue: "20270104T090000Z")
        let later = ICalRecurrenceID(rawValue: "20270118T090000Z")
        let changed = ICalRecurrenceID(rawValue: "20270113T090000Z")
        #expect(calendar.scopes(for: first) == [.series])
        #expect(calendar.scopes(for: later) == [.occurrence, .future, .series])
        #expect(calendar.scopes(for: later, changingRule: true) == [.future])
        #expect(calendar.scopes(for: later, asAttendee: true) == [.series])
        #expect(calendar.scopes(for: changed) == [.occurrence])
        #expect(calendar.scopes(for: changed, asAttendee: true) == [.occurrence])
        #expect(calendar.scopes(for: ICalRecurrenceID(rawValue: "20270119T090000Z")).isEmpty)

        // With DTSTART deleted, the next one is the first.
        let excluded = try Self.fixture("ical-series-first-excluded")
        #expect(excluded.scopes(for: ICalRecurrenceID(rawValue: "20270111T070000Z")) == [.series])
        let single = try Self.object("DTSTART:20270104T080000Z")
        #expect(single.scopes(for: ICalRecurrenceID(rawValue: "20270104T080000Z")) == [.occurrence])
    }

    @Test func refusesAScopeThatIsNotOffered() throws {
        let calendar = try Self.fixture("event-standup")
        let first = ICalRecurrenceID(rawValue: "20261006T073000Z")
        var edited = try #require(calendar.component(at: first))
        edited.setProperty("SUMMARY", to: "Other")
        #expect(throws: ICalEditError.scopeNotOffered) {
            try calendar.changing(first, to: edited, scope: .occurrence)
        }
        #expect(throws: ICalEditError.scopeNotOffered) { try calendar.deleting(first, scope: .future) }
        #expect(throws: ICalEditError.occurrenceNotFound) {
            try calendar.deleting(ICalRecurrenceID(rawValue: "20261010T073000Z"), scope: .occurrence)
        }
        // A new rule for one occurrence would be lost without a word.
        let later = ICalRecurrenceID(rawValue: "20261008T073000Z")
        var ruled = try #require(calendar.component(at: later))
        ruled.recurrence = .rule(ICalRecurrenceRule(frequency: .daily))
        #expect(throws: ICalEditError.scopeNotOffered) {
            try calendar.changing(later, to: ruled, scope: .series)
        }
    }

    // MARK: - This occurrence

    @Test func changingOneOccurrenceAddsAnOverrideAndTouchesNothingElse() throws {
        let calendar = try Self.fixture("event-standup")
        // After the autumn change: 09:30 is 08:30 UTC now.
        let id = ICalRecurrenceID(rawValue: "20261027T083000Z")
        var edited = try #require(calendar.component(at: id))
        #expect(edited.property("DTSTART")?.serializedLine == "DTSTART;TZID=Europe/Berlin:20261027T093000")
        #expect(edited.property("DTEND")?.serializedLine == "DTEND;TZID=Europe/Berlin:20261027T094500")
        edited.setProperty("DTSTART", to: "20261028T140000", parameters: Self.berlin)
        edited.setProperty("DTEND", to: "20261028T150000", parameters: Self.berlin)

        let result = try Self.updated(try calendar.changing(id, to: edited, scope: .occurrence, timestamp: Self.now))
        let difference = Self.difference(calendar, result)
        #expect(difference.gone.isEmpty)
        #expect(difference.added.count == result.events.last.map { $0.component.lines().count })

        let override = try #require(result.events.last)
        #expect(
            override.component.property("RECURRENCE-ID")?.serializedLine
                == "RECURRENCE-ID;TZID=Europe/Berlin:20261027T093000")
        #expect(override.recurrenceRule == nil)
        #expect(override.sequence == 1)
        #expect(override.component.property("DTSTAMP")?.rawValue == Self.stamp)
        // Moved, so whoever had accepted is asked again.
        #expect(override.attendee(matching: "bob@globex.example")?.partstat == .needsAction)
        #expect(
            try Self.starts(result, "20261026T000000Z", "20261029T000000Z")
                == ["20261026T083000Z", "20261028T083000Z", "20261028T130000Z"])

        // Editing it once more changes that override and adds no second one.
        var again = try #require(result.component(at: id))
        again.setProperty("LOCATION", to: "Room 3")
        let twice = try Self.updated(try result.changing(id, to: again, scope: .occurrence, timestamp: Self.now))
        #expect(twice.events.count == 2)
        #expect(twice.events.last?.location == "Room 3")
        #expect(twice.events.last?.sequence == 2)
    }

    @Test func aNewTitleRaisesTheSequenceAndKeepsTheAnswers() throws {
        let calendar = try Self.fixture("event-standup")
        let id = ICalRecurrenceID(rawValue: "20261008T073000Z")
        var edited = try #require(calendar.component(at: id))
        edited.setProperty("SUMMARY", to: "Retro")
        let result = try Self.updated(try calendar.changing(id, to: edited, scope: .occurrence, timestamp: Self.now))
        #expect(result.events.last?.sequence == 1)
        #expect(result.events.last?.attendee(matching: "bob@globex.example")?.partstat == .accepted)

        var recoloured = try #require(calendar.component(at: id))
        recoloured.setProperty("COLOR", to: "red")
        let quiet = try Self.updated(try calendar.changing(id, to: recoloured, scope: .occurrence, timestamp: Self.now))
        #expect(quiet.events.last?.sequence == 0)

        let unchanged = try #require(calendar.component(at: id))
        #expect(try calendar.changing(id, to: unchanged, scope: .occurrence) == .updated(calendar))
    }

    // MARK: - Whole series

    @Test func aSeriesEditFromALaterOccurrenceKeepsTheTimes() throws {
        let calendar = try Self.fixture("event-standup")
        let id = ICalRecurrenceID(rawValue: "20261008T073000Z")
        var edited = try #require(calendar.component(at: id))
        edited.setProperty("SUMMARY", to: "Retro")
        edited.setProperty("DTSTART", to: "20261008T110000", parameters: Self.berlin)
        edited.alarms = [ICalAlarm(action: .display, trigger: .beforeOrAfterStart(ICalDuration(seconds: -600)))]

        let result = try Self.updated(try calendar.changing(id, to: edited, scope: .series, timestamp: Self.now))
        let difference = Self.difference(calendar, result)
        #expect(difference.gone.sorted() == ["DTSTAMP:20261003T090000Z", "SEQUENCE:0", "SUMMARY:Daily standup"])
        #expect(
            difference.added.sorted() == [
                "ACTION:DISPLAY", "BEGIN:VALARM", "DTSTAMP:\(Self.stamp)", "END:VALARM", "LAST-MODIFIED:\(Self.stamp)",
                "SEQUENCE:1", "SUMMARY:Retro", "TRIGGER:-PT10M",
            ])
    }

    @Test func movingTheFirstOccurrenceMovesWhatHangsOffIt() throws {
        let calendar = try ICalendar.parse(
            """
            BEGIN:VCALENDAR
            VERSION:2.0
            BEGIN:VEVENT
            UID:u
            DTSTART;TZID=Europe/Berlin:20270315T100000
            DTEND;TZID=Europe/Berlin:20270315T110000
            RRULE:WKST=MO;FREQ=WEEKLY;UNTIL=20270412T080000Z
            EXDATE:20270322T090000Z
            SUMMARY:Series
            END:VEVENT
            BEGIN:VEVENT
            UID:u
            RECURRENCE-ID;TZID=Europe/Berlin:20270405T100000
            DTSTART;TZID=Europe/Berlin:20270406T120000
            SUMMARY:Override
            END:VEVENT
            END:VCALENDAR
            """)
        let first = ICalRecurrenceID(rawValue: "20270315T090000Z")
        #expect(
            try Self.starts(calendar, "20270301T000000Z", "20270501T000000Z")
                == ["20270315T090000Z", "20270329T080000Z", "20270406T100000Z", "20270412T080000Z"])
        var edited = try #require(calendar.component(at: first))
        edited.setProperty("DTSTART", to: "20270316T153000", parameters: Self.berlin)
        edited.setProperty("DTEND", to: "20270316T163000", parameters: Self.berlin)
        let result = try Self.updated(try calendar.changing(first, to: edited, scope: .series, timestamp: Self.now))
        // The deleted week stays deleted, the last week stays, the override keeps its own time.
        #expect(
            try Self.starts(result, "20270301T000000Z", "20270501T000000Z")
                == ["20270316T143000Z", "20270330T133000Z", "20270406T100000Z", "20270413T133000Z"])
        #expect(result.events.first?.recurrenceRule == "WKST=MO;FREQ=WEEKLY;UNTIL=20270413T133000Z")

        // From a time to a whole day, everything becomes a date.
        var allDay = try #require(calendar.component(at: first))
        allDay.setProperty("DTSTART", to: "20270315", parameters: [DirectoryParameter(name: "VALUE", values: ["DATE"])])
        allDay.setProperty("DTEND", to: "20270316", parameters: [DirectoryParameter(name: "VALUE", values: ["DATE"])])
        let days = try Self.updated(try calendar.changing(first, to: allDay, scope: .series, timestamp: Self.now))
        #expect(days.events.first?.component.property("EXDATE")?.serializedLine == "EXDATE;VALUE=DATE:20270322")
        #expect(days.events.first?.recurrenceRule == "WKST=MO;FREQ=WEEKLY;UNTIL=20270412")
        #expect(
            days.events.last?.component.property("RECURRENCE-ID")?.serializedLine
                == "RECURRENCE-ID;VALUE=DATE:20270405")
    }

    @Test func aLongerFirstOccurrenceLeavesOverridesAlone() throws {
        let calendar = try Self.fixture("ical-series-override-moved-inside")
        let first = ICalRecurrenceID(rawValue: "20270104T090000Z")
        var edited = try #require(calendar.component(at: first))
        edited.setProperty("DTEND", to: "20270104T113000", parameters: Self.berlin)
        let result = try Self.updated(try calendar.changing(first, to: edited, scope: .series, timestamp: Self.now))
        #expect(
            Self.difference(calendar, result).gone.sorted() == [
                "DTEND;TZID=Europe/Berlin:20270104T110000", "DTSTAMP:20261224T000000Z",
            ])
    }

    // MARK: - This and future

    @Test func thisAndFutureGivesTwoObjects() throws {
        let calendar = try Self.fixture("ical-series-count-with-exceptions")
        let all = try Self.starts(calendar, "20270101T000000Z", "20280101T000000Z")
        #expect(all == ["20270104T070000Z", "20270118T070000Z", "20270201T070000Z", "20270208T070000Z"])
        let id = ICalRecurrenceID(rawValue: "20270118T070000Z")
        var edited = try #require(calendar.component(at: id))
        #expect(edited.property("RRULE")?.rawValue == "FREQ=WEEKLY;COUNT=4")
        edited.setProperty("DTSTART", to: "20270118T100000", parameters: Self.berlin)
        edited.setProperty("DTEND", to: "20270118T110000", parameters: Self.berlin)

        let (original, future) = try Self.split(
            try calendar.changing(id, to: edited, scope: .future, newUID: "new", timestamp: Self.now))
        #expect(original.events.first?.recurrenceRule == "FREQ=WEEKLY;UNTIL=20270118T065959Z")
        #expect(try Self.starts(original, "20270101T000000Z", "20280101T000000Z") == ["20270104T070000Z"])
        // The week of 25 January was deleted before the edit and stays deleted (ADR-0171).
        #expect(
            try Self.starts(future, "20270101T000000Z", "20280101T000000Z")
                == ["20270118T090000Z", "20270201T090000Z", "20270208T090000Z"])
        let event = try #require(future.events.first)
        #expect(event.uid == "new")
        #expect(event.sequence == 0)
        #expect(future.timezones == calendar.timezones)
        #expect(
            event.component.property("RELATED-TO")?.serializedLine
                == "RELATED-TO;RELTYPE=SIBLING:\(original.events.first?.uid ?? "")")
        #expect(original.events.first?.component.property("RELATED-TO")?.rawValue == "new")
        // The first exception is still written the way its author wrote it.
        #expect(original.root.lines().contains("EXDATE;TZID=Europe/Berlin:20270111T080000"))
        #expect(!original.root.lines().contains("EXDATE:20270125T070000Z"))
    }

    @Test func aNewSeriesInvitesEverybodyAgain() throws {
        let calendar = try Self.fixture("event-standup")
        let id = ICalRecurrenceID(rawValue: "20261008T073000Z")
        var edited = try #require(calendar.component(at: id))
        edited.recurrence = .rule(ICalRecurrenceRule(frequency: .weekly, count: 3))
        let (original, future) = try Self.split(
            try calendar.changing(id, to: edited, scope: .future, newUID: "new", timestamp: Self.now))
        let bob = try #require(future.events.first?.attendee(matching: "bob@globex.example"))
        #expect(bob.partstat == .needsAction)
        #expect(bob.rsvp)
        #expect(bob.role == "OPT-PARTICIPANT")
        #expect(try Self.expand(future, "20261001T000000Z", "20271001T000000Z").count == 3)
        // The part they agreed to has not changed for them.
        #expect(original.events.first?.attendee(matching: "bob@globex.example")?.partstat == .accepted)
        #expect(original.events.first?.sequence == 1)
    }

    @Test func thisAndFutureEndsAnAllDayRuleWithADate() throws {
        let calendar = try Self.fixture("ical-series-all-day-weekly")
        let id = ICalRecurrenceID(rawValue: "20270322")
        var edited = try #require(calendar.component(at: id))
        #expect(edited.property("DTEND")?.serializedLine == "DTEND;VALUE=DATE:20270324")
        edited.setProperty("SUMMARY", to: "Later")
        let (original, future) = try Self.split(
            try calendar.changing(id, to: edited, scope: .future, timestamp: Self.now))
        #expect(original.events.first?.recurrenceRule == "FREQ=WEEKLY;UNTIL=20270321")
        #expect(future.events.first?.recurrenceRule == "FREQ=WEEKLY;UNTIL=20270419")
        #expect(future.events.first?.component.property("EXDATE")?.serializedLine == "EXDATE;VALUE=DATE:20270329")
    }

    // MARK: - Deleting

    @Test func deletingOneOccurrenceAddsOneLine() throws {
        let calendar = try Self.fixture("event-standup")
        let id = ICalRecurrenceID(rawValue: "20261027T083000Z")
        let result = try Self.updated(try calendar.deleting(id, scope: .occurrence, timestamp: Self.now))
        let difference = Self.difference(calendar, result)
        #expect(difference.gone.sorted() == ["DTSTAMP:20261003T090000Z", "SEQUENCE:0"])
        #expect(
            difference.added.sorted() == [
                "DTSTAMP:\(Self.stamp)", "EXDATE;TZID=Europe/Berlin:20261027T093000", "LAST-MODIFIED:\(Self.stamp)",
                "SEQUENCE:1",
            ])
        // Nobody's plans changed except that one is off, so the answers stand.
        #expect(result.events.first?.attendee(matching: "bob@globex.example")?.partstat == .accepted)
        #expect(
            try Self.starts(result, "20261026T000000Z", "20261029T000000Z") == ["20261026T083000Z", "20261028T083000Z"])
    }

    @Test func deletingAnOverrideDoesNotBringTheOriginalBack() throws {
        let calendar = try Self.fixture("ical-series-override-moved-outside")
        let id = ICalRecurrenceID(rawValue: "20270113T090000Z")
        let result = try Self.updated(try calendar.deleting(id, scope: .occurrence, timestamp: Self.now))
        #expect(result.events.count == 1)
        #expect(try Self.starts(result, "20270111T000000Z", "20270118T000000Z") == ["20270111T090000Z"])
    }

    @Test func deletingEverythingThatIsLeftDeletesTheObject() throws {
        let calendar = try Self.object(
            "DTSTART:20270104T080000Z", "RRULE:FREQ=DAILY;COUNT=2", "EXDATE:20270104T080000Z")
        let last = ICalRecurrenceID(rawValue: "20270105T080000Z")
        #expect(try calendar.deleting(last, scope: .series) == .deleted)
        let invited = try Self.fixture("ical-series-override-without-series")
        let one = try Self.updated(
            try invited.deleting(ICalRecurrenceID(rawValue: "20270113T090000Z"), scope: .occurrence))
        #expect(one.events.count == 1)
        #expect(
            try one.deleting(ICalRecurrenceID(rawValue: "20270210T090000Z"), scope: .occurrence) == .deleted)
    }

    // MARK: - Every recorded series

    /// Renames, then deletes, a later occurrence of every recorded series in every scope it
    /// offers. The times must come out as the scope says, and no line may change that the edit is
    /// not about.
    @Test(arguments: try ICalOracleTests.recorded())
    func everyScopeKeepsTimesAndUntouchedLines(_ series: ICalOracleTests.Series) throws {
        let calendar = try series.calendar()
        let window = try Moment.date("20200101T000000Z")..<Moment.date("20330101T000000Z")
        func slots(_ calendar: ICalendar) -> [String] {
            calendar.occurrences(in: window, displayZone: .gmt, limit: 2_000).occurrences.map(ICalOracleTests.describe)
        }
        // Cut off at the same slot on both sides, since an endless series fills the limit.
        let before = Array(slots(calendar).prefix(1_000))
        let occurrences = calendar.occurrences(in: window, displayZone: .gmt, limit: 40).occurrences
        guard occurrences.count > 2 else { return }
        let target = occurrences[2]
        let id = target.recurrenceID
        let position = try #require(before.firstIndex(of: ICalOracleTests.describe(target)))

        for scope in calendar.scopes(for: id) {
            var edited = try #require(calendar.component(at: id))
            edited.setProperty("SUMMARY", to: "Renamed")
            let bookkeeping: Set = [
                "SUMMARY", "DTSTAMP", "LAST-MODIFIED", "SEQUENCE", "RELATED-TO", "RRULE", "EXDATE", "RDATE",
            ]
            func expectOnlyBookkeeping(_ result: ICalendar, _ label: String) {
                for line in Self.difference(calendar, result).gone {
                    let name = String(line.prefix { $0 != ":" && $0 != ";" })
                    #expect(bookkeeping.contains(name), "\(label) lost \(line)")
                }
            }
            switch try calendar.changing(id, to: edited, scope: scope, timestamp: Self.now) {
            case .updated(let result):
                #expect(Array(slots(result).prefix(1_000)) == before, "changing \(scope)")
                expectOnlyBookkeeping(result, "changing \(scope)")
            case .split(let original, let future):
                // Overrides from here on are replaced, so only a series without one is compared.
                guard calendar.events.count == 1 else { continue }
                #expect(Array((slots(original) + slots(future)).prefix(1_000)) == before, "changing \(scope)")
                expectOnlyBookkeeping(original, "changing \(scope)")
            case .deleted: Issue.record("a change deleted the object")
            }

            switch try calendar.deleting(id, scope: scope, timestamp: Self.now) {
            case .updated(let result):
                var expected = before
                if scope == .future { expected.removeSubrange(position...) } else { expected.remove(at: position) }
                #expect(Array(slots(result).prefix(expected.count)) == expected, "deleting \(scope)")
                if scope == .future { #expect(slots(result).count == expected.count) }
                if calendar.events.count == 1 { expectOnlyBookkeeping(result, "deleting \(scope)") }
            case .deleted: #expect(scope == .series)
            case .split: Issue.record("a deletion made a second object")
            }
        }
    }
}
