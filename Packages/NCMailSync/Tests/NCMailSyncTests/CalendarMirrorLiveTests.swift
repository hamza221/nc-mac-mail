// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Darwin
import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import Testing

@testable import NCMailSync

/// WS-49's live acceptance, against a real Nextcloud:
///
/// ```
/// NCMAIL_LIVE_DAV=http://nextcloud.local NCMAIL_LIVE_USER=admin NCMAIL_LIVE_PASSWORD=admin \
///   NCMAIL_LIVE_CALENDAR=ncmail-ws49-live \
///   swift test --build-system native --filter CalendarMirrorLiveTests
/// ```
///
/// The calendar has to exist and is emptied at the end, not deleted: the server lets a user make
/// ten calendars an hour. `NCMAIL_LIVE_OBJECTS` is how many objects the timing puts in it (1,000).
@Suite("Calendar mirror against a live server", .serialized)
struct CalendarMirrorLiveTests {
    static let calendarName = ProcessInfo.processInfo.environment["NCMAIL_LIVE_CALENDAR"]

    private struct Live {
        let dav: DAVClient
        let mail: MailClient
        let identity: ServerIdentity
        let calendar: URL
        let store: MailStore
        let folder: URL
        let loginId: Int64
        let check: ServerFeatureCheck
        let sync: CalendarSync

        init() async throws {
            let environment = ProcessInfo.processInfo.environment
            let server = try #require(environment["NCMAIL_LIVE_DAV"].flatMap(URL.init(string:)))
            let user = try #require(environment["NCMAIL_LIVE_USER"])
            let credentials = BasicCredentials(
                loginName: user, appPassword: try #require(environment["NCMAIL_LIVE_PASSWORD"]))
            dav = DAVClient(server: server, credentials: credentials)
            mail = MailClient(server: server, credentials: credentials, clientVersion: "ws49-live")
            identity = ServerIdentity(serverURL: server, loginName: user)
            let home = try #require(try await dav.discoverHomeSets().calendarHome)
            calendar = home.appending(
                path: try #require(CalendarMirrorLiveTests.calendarName), directoryHint: .isDirectory)
            folder = URL(fileURLWithPath: NSTemporaryDirectory())
                .appending(path: "ncmail-calendars-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            store = try MailStore(url: folder.appending(path: "mirror.sqlite", directoryHint: .notDirectory))
            let id = try #require(try await store.ensureLogin(identity).id)
            loginId = id
            let check = ServerFeatureCheck(store: store, client: mail, loginId: id)
            self.check = check
            sync = CalendarSync(
                store: store, client: dav, loginId: id, pendingWrites: { [] }, snapshot: { await check.snapshot() })
        }

        func put(_ name: String, _ component: String) async throws {
            let text = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//WS49//EN\r\n\(component)\r\nEND:VCALENDAR\r\n"
            try await dav.put(
                calendar.appending(path: name), data: Data(text.utf8), contentType: "text/calendar; charset=utf-8")
        }

        func row() async throws -> CalendarRecord {
            try #require(try await store.calendars(loginId: loginId).first { $0.url == calendar.absoluteString })
        }

        func object(_ name: String) async throws -> CalendarObjectRecord? {
            try await store.calendarObject(
                calendarId: try #require(try await row().id),
                href: calendar.appending(path: name).path(percentEncoded: true))
        }

        /// Sixteen requests at a time.
        func inParallel(_ count: Int, _ work: @escaping @Sendable (Int) async throws -> Void) async throws {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0..<count {
                    if index >= 16 { try await group.next() }
                    group.addTask { try await work(index) }
                }
                try await group.waitForAll()
            }
        }

        func clean() async throws {
            let left = try await dav.syncCollection(calendar, token: nil).changed.map { dav.resolve(href: $0.href) }
            try await inParallel(left.count) { [dav] in try await dav.delete(left[$0], permanently: true) }
            try FileManager.default.removeItem(at: folder)
        }
    }

    @Test(.enabled(if: calendarName != nil), .timeLimit(.minutes(5)))
    func aSeriesAnEditAndADelete() async throws {
        let live = try await Live()
        try await live.put(
            "series.ics",
            "BEGIN:VEVENT\r\nUID:ws49-live-series\r\nDTSTAMP:20261224T100000Z\r\nDTSTART:20270104T080000Z\r\nDTEND:20270104T083000Z\r\nRRULE:FREQ=WEEKLY;COUNT=10\r\nSUMMARY:WS49 series\r\nEND:VEVENT"
        )
        try await live.put(
            "single.ics",
            "BEGIN:VEVENT\r\nUID:ws49-live-single\r\nDTSTAMP:20261224T100000Z\r\nDTSTART:20270114T090000Z\r\nDTEND:20270114T100000Z\r\nSUMMARY:WS49 single\r\nEND:VEVENT"
        )

        let first = try #require(await live.sync.syncNow())
        #expect(first.homesFailed == 0 && first.calendarsFailed == 0)
        // Read before the calendars were there.
        let snapshot = try #require(try await live.store.serverSnapshot(loginId: live.loginId)?.snapshot)
        #expect(snapshot.version >= ServerVersion(30))
        let series = try #require(try await live.object("series.ics"))
        #expect(series.lastEnd == 1_804_494_600 && series.version == 1)
        #expect(try await live.object("single.ics") != nil)
        #expect(try await live.row().syncToken != nil)

        try await live.put(
            "series.ics",
            "BEGIN:VEVENT\r\nUID:ws49-live-series\r\nDTSTAMP:20261224T110000Z\r\nDTSTART:20270104T090000Z\r\nDTEND:20270104T093000Z\r\nRRULE:FREQ=WEEKLY\r\nSUMMARY:WS49 renamed\r\nSEQUENCE:1\r\nEND:VEVENT"
        )
        // Not into the trash: the server refuses to put a second object of this name there.
        try await live.dav.delete(live.calendar.appending(path: "single.ics"), permanently: true)

        let id = try #require(try await live.row().id)
        let second = try #require(await live.sync.syncNow(calendarId: id))
        #expect(second.objectsWritten == 1 && second.objectsDeleted == 1)
        let edited = try #require(try await live.object("series.ics"))
        #expect(edited.id == series.id && edited.version == 2 && edited.lastEnd == nil)
        #expect(edited.summary == "WS49 renamed")
        #expect(try await live.object("single.ics") == nil)
        try await live.clean()
    }

    @Test(.enabled(if: calendarName != nil), .timeLimit(.minutes(30)))
    func theFirstSyncOfAThousandObjects() async throws {
        let live = try await Live()
        let count = ProcessInfo.processInfo.environment["NCMAIL_LIVE_OBJECTS"].flatMap(Int.init) ?? 1000
        let clock = ContinuousClock()
        let seeding = try await clock.measure {
            try await live.inParallel(count) { try await live.put("ws49-\($0).ics", Self.component($0)) }
        }

        let memoryBefore = Self.peakMemory()
        var first: CalendarSyncReport?
        let firstTime = await clock.measure { first = await live.sync.syncNow() }
        let memoryAfter = Self.peakMemory()
        var second: CalendarSyncReport?
        let secondTime = await clock.measure { second = await live.sync.syncNow() }
        let id = try #require(try await live.row().id)
        let mirrored = try await live.store.calendarObjectETags(calendarId: id).count
        try await live.store.setCalendarSyncToken(nil, lastSyncAt: 0, calendarId: id)
        var full: CalendarSyncReport?
        let fullTime = await clock.measure { full = await live.sync.syncNow(calendarId: id) }
        try await live.clean()

        let report = try #require(first)
        Issue.record(
            """
            live calendar mirror: \(count) objects seeded in \(seeding); first pass \(firstTime), \
            \(report.calendarsListed) calendars, \(report.objectsWritten) written, \(report.multigetRequests) \
            multigets, peak memory \(memoryBefore) MB before and \(memoryAfter) MB after; second pass \(secondTime), \
            \(second?.calendarsSynced ?? -1) synced; full compare \(fullTime), \(full?.objectsWritten ?? -1) written
            """)
        #expect(mirrored == count)
        #expect(second?.objectsWritten == 0 && full?.objectsWritten == 0 && full?.objectsDeleted == 0)
    }

    /// A tenth each of tasks, all-day events, meetings and endless series; the rest are plain.
    private static func component(_ index: Int) -> String {
        let day = String(format: "2027%02d%02d", 1 + index % 12, 1 + index % 28)
        let hour = String(format: "%02d", 7 + index % 11)
        let common = "UID:ws49-live-\(index)\r\nDTSTAMP:20261224T100000Z\r\nSUMMARY:WS49 object \(index)"
        let timed = "DTSTART:\(day)T\(hour)0000Z\r\nDTEND:\(day)T\(hour)4500Z"
        switch index % 10 {
        case 0: return "BEGIN:VTODO\r\n\(common)\r\nDUE:\(day)T\(hour)0000Z\r\nEND:VTODO"
        case 1: return "BEGIN:VEVENT\r\n\(common)\r\nDTSTART;VALUE=DATE:\(day)\r\nEND:VEVENT"
        case 2: return "BEGIN:VEVENT\r\n\(common)\r\n\(timed)\r\nRRULE:FREQ=WEEKLY\r\nEND:VEVENT"
        case 3:
            return "BEGIN:VEVENT\r\n\(common)\r\n\(timed)\r\nRRULE:FREQ=DAILY;COUNT=200\r\nLOCATION:Room 1\r\nEND:VEVENT"
        default:
            return
                "BEGIN:VEVENT\r\n\(common)\r\n\(timed)\r\nLOCATION:Room \(index % 7)\r\nDESCRIPTION:"
                + String(repeating: "Notes for the meeting. ", count: 12) + "\r\nEND:VEVENT"
        }
    }

    /// The highest resident size of this process so far.
    private static func peakMemory() -> Int {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return usage.ru_maxrss / 1_048_576
    }
}
