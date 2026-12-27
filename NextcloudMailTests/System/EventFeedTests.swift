// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import Testing

@testable import NextcloudMail

@Suite("Events in Spotlight and the widgets")
@MainActor
struct EventFeedTests {
    @MainActor
    private final class Fixture {
        let mirror: CalendarMirrorFixture
        let shell: CalendarShell
        let inn: Int64
        var isSignedOut = false
        private(set) lazy var access = SignedInCalendars(catalog: shell.catalog) { [weak self] in
            self?.isSignedOut ?? true
        }

        init(logins: [String] = ["lorelai"]) async throws {
            mirror = try await CalendarMirrorFixture(logins: logins)
            inn = try await mirror.calendar("Inn")
            // The feeds look around the real today.
            shell = CalendarShell(store: mirror.store)
            watch(mirror.logins)
            let catalog = shell.catalog
            #expect(await waitUntil { catalog.isLoaded })
        }

        func watch(_ logins: [CalendarMirrorFixture.Login]) {
            shell.catalog.watch(logins.map { ($0.sessionId, $0.identity) })
        }

        func add(_ uid: String, hours: Double, _ lines: [String] = [], to calendar: Int64? = nil) async throws -> Int64
        {
            let start = Date.now.addingTimeInterval(hours * 3_600)
            let text = start.formatted(.iso8601.dateSeparator(.omitted).timeSeparator(.omitted))
            return try await mirror.add(
                uid, ["SUMMARY:\(uid)", "DTSTART:\(text)", "DURATION:PT1H"] + lines, to: calendar ?? inn)
        }

        func hide(_ calendar: Int64) async throws {
            var row = try #require(try await mirror.store.calendar(id: calendar))
            row.isEnabled = false
            try await mirror.store.upsert(calendar: row)
        }
    }

    private func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<1_000 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test func spotlightFollowsWhatIsShownAndSignedIn() async throws {
        let f = try await Fixture(logins: ["lorelai", "rory"])
        let kitchen = try await f.mirror.calendar("Kitchen", position: 1)
        let yale = try await f.mirror.calendar("Yale", login: 1)
        let tasting = try await f.add(
            "Tasting", hours: 24,
            ["LOCATION:Library", "ATTENDEE;CN=Sookie:mailto:sookie@example.invalid", "DESCRIPTION:Wine"], to: kitchen)
        let standUp = try await f.add("Stand-up", hours: -48, ["RRULE:FREQ=DAILY"])
        let seminar = try await f.add("Seminar", hours: 5, to: yale)
        let index = InMemorySpotlightIndex()
        let feed = SystemIntegration.feedSpotlightEvents(
            store: f.mirror.store, access: f.access, indexer: SpotlightIndexer(index: index))
        defer { feed.cancel() }
        func ids() async -> Set<String> { Set(await index.items.keys) }

        #expect(await eventually { await ids() == ["event:\(tasting)", "event:\(standUp)", "event:\(seminar)"] })
        #expect(await index.clearedDomains == ["events"])
        let entry = try #require(await index.items["event:\(tasting)"])
        #expect(entry.title == "Tasting")
        #expect(entry.location == "Library")
        #expect(entry.people == ["Sookie"])
        #expect(entry.emails == ["sookie@example.invalid"])
        #expect(entry.detail == "Library · Wine")
        #expect(entry.date != nil)
        // The first date of a series is not when it happens.
        #expect(await index.items["event:\(standUp)"]?.date == nil)
        #expect(SpotlightIdentifier.link(for: entry.identifier) == .event(id: tasting, recurrenceID: nil))

        await index.resetLog()
        _ = try await f.add("Stand-up", hours: -48, ["RRULE:FREQ=WEEKLY", "LOCATION:Lobby"])
        #expect(await eventually { await index.items["event:\(standUp)"]?.location == "Lobby" })
        #expect(await index.upserted == ["event:\(standUp)"])

        try await f.hide(kitchen)
        #expect(await eventually { await ids() == ["event:\(standUp)", "event:\(seminar)"] })
        // Signed out with the local copy kept.
        f.watch([f.mirror.logins[0]])
        #expect(await eventually { await ids() == ["event:\(standUp)"] })
        f.isSignedOut = true
        f.watch([])
        #expect(await eventually { await ids().isEmpty })
    }

    @Test func theWidgetsEvents() async throws {
        let f = try await Fixture()
        _ = try await f.add("Running", hours: -0.5)
        _ = try await f.add("Over", hours: -3)
        _ = try await f.add("Soon", hours: 2, ["LOCATION:Library\\, upstairs", "COLOR:red"])
        _ = try await f.add("Cancelled", hours: 3, ["STATUS:CANCELLED"])
        _ = try await f.add(
            "Declined", hours: 3, ["ATTENDEE;PARTSTAT=DECLINED:mailto:\(CalendarMirrorFixture.ownAddress)"])
        _ = try await f.add("Next month", hours: 24 * 30)
        let file = FileManager.default.temporaryDirectory.appending(path: "ws58-\(UUID().uuidString)/snapshot.json")
        let writer = WidgetSnapshotWriter(fileURL: file, reload: {})
        // Mail's half is there already.
        await writer.update(important: [], unread: [], unreadCount: 7)
        let feed = SystemIntegration.feedWidgetEvents(
            store: f.mirror.store, access: f.access, shell: f.shell, writer: writer)
        defer { feed.cancel() }
        func read() -> WidgetSnapshot? { WidgetSnapshot.read(from: file) }
        #expect(await eventually { read()?.events.map(\.title) == ["Running", "Soon"] })
        let soon = try #require(read()?.events.last)
        #expect(soon.location == "Library, upstairs")
        #expect(soon.color == "#FF0000")
        #expect(soon.calendar == "Inn")
        #expect(read()?.unreadCount == 7)
        // Mail writes again and the events stay.
        await writer.update(important: [], unread: [], unreadCount: 8)
        #expect(read()?.events.count == 2)
        try await f.hide(f.inn)
        #expect(await eventually { read()?.events.isEmpty == true })
        #expect(read()?.unreadCount == 8)
    }
}

@Suite("Widget content")
struct CalendarWidgetContentTests {
    private static func event(
        _ title: String, _ start: String, _ end: String, zone: String = "Europe/Berlin", isAllDay: Bool = false
    ) throws -> WidgetSnapshot.Event {
        let grid = try GridFixture(zone: isAllDay ? "GMT" : zone)
        return WidgetSnapshot.Event(
            objectId: 1, recurrenceID: title, title: title, location: nil,
            start: Int64(try grid.date(start).timeIntervalSince1970),
            end: Int64(try grid.date(end).timeIntervalSince1970), isAllDay: isAllDay, color: "#0082C9",
            calendar: "Inn")
    }

    private static func rows(
        _ events: [WidgetSnapshot.Event], at now: String, zone: String = "Europe/Berlin"
    ) throws
        -> [String]
    {
        let grid = try GridFixture(zone: zone)
        return CalendarWidgetContent(
            WidgetSnapshot(writtenAt: 0, important: [], unread: [], events: events), now: try grid.date(now),
            calendar: grid.calendar, locale: Locale(identifier: "en_GB")
        ).rows.map { "\($0.event.title): \($0.when)\($0.isToday ? "" : " (later)")" }
    }

    @Test func itGoesOnWithoutTheApp() throws {
        let events = [
            try Self.event("Fair", "2027-01-14", "2027-01-15", isAllDay: true),
            try Self.event("Tasting", "2027-01-14 10:00", "2027-01-14 11:00"),
            try Self.event("Town meeting", "2027-01-15 19:00", "2027-01-15 21:00"),
            try Self.event("Wedding", "2027-01-20", "2027-01-21", isAllDay: true),
        ]
        #expect(
            try Self.rows(events, at: "2027-01-14 09:00") == [
                "Fair: Today, all day", "Tasting: 10:00 – 11:00", "Town meeting: Tomorrow, 19:00 (later)",
                "Wedding: Wed 20 Jan (later)",
            ])
        #expect(
            try Self.rows(events, at: "2027-01-14 10:30").prefix(2) == [
                "Fair: Today, all day", "Tasting: Now, until 11:00",
            ])
        #expect(try Self.rows(events, at: "2027-01-14 11:00").count == 3)
        #expect(
            try Self.rows(events, at: "2027-01-15 00:00") == [
                "Town meeting: 19:00 – 21:00", "Wedding: Wed 20 Jan (later)",
            ])

        let grid = try GridFixture()
        let snapshot = WidgetSnapshot(writtenAt: 0, important: [], unread: [], events: events)
        let now = try grid.date("2027-01-14 09:00")
        let moments = CalendarWidgetContent.moments(snapshot, now: now, calendar: grid.calendar)
        #expect(moments.first == now)
        #expect(moments == moments.sorted())
        for moment in ["2027-01-14 10:00", "2027-01-14 11:00", "2027-01-15 00:00", "2027-01-15 21:00"] {
            #expect(moments.contains(try grid.date(moment)))
        }
    }

    /// A day stays the day it is when the Mac travels.
    @Test func anAllDayEventInAnotherZone() throws {
        let fair = try Self.event("Fair", "2027-01-14", "2027-01-15", isAllDay: true)
        #expect(try Self.rows([fair], at: "2027-01-14 20:00", zone: "America/Los_Angeles") == ["Fair: Today, all day"])
        #expect(
            try Self.rows([fair], at: "2027-01-13 20:00", zone: "America/Los_Angeles") == ["Fair: Tomorrow (later)"])
    }

    @Test func theFileOfVersionOneIsRead() throws {
        let old = Data(
            #"{"version":1,"writtenAt":5,"important":[],"unread":[{"id":1,"subject":"S","sender":"A","sentAt":0,"isUnread":true}]}"#
                .utf8)
        let url = FileManager.default.temporaryDirectory.appending(path: "ws58-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try old.write(to: url)
        let snapshot = try #require(WidgetSnapshot.read(from: url))
        #expect(snapshot.unreadCount == 1)
        #expect(snapshot.events.isEmpty)
        let events = try (0..<30).map { _ in try Self.event("E", "2027-01-14 10:00", "2027-01-14 11:00") }
        #expect(WidgetSnapshot(writtenAt: 0, important: [], unread: [], events: events).events.count == 20)
    }
}
