// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// An in-memory mirror with calendars in it, for one login or two.
///
/// Objects go in through the mapping sync uses, so their columns are what a sync would have
/// written. The events are made up here on purpose: they exercise drawing rules, not decoding.
@MainActor
struct CalendarMirrorFixture {
    struct Login {
        let id: Int64
        let identity: ServerIdentity
        var sessionId: String {
            AccountSession.identifier(server: identity.serverURL, loginName: identity.loginName)
        }
    }

    static let ownAddress = "lorelai@example.invalid"

    let store: MailStore
    let clock: CalendarClock
    private(set) var logins: [Login] = []

    /// A clock that stands at a wall-clock time in a zone, Monday first.
    static func clock(at text: String, zone: String = "Europe/Berlin") throws -> CalendarClock {
        let grid = try GridFixture(zone: zone)
        let now = try grid.date(text)
        return CalendarClock(now: { now }, system: { grid.calendar }, center: NotificationCenter())
    }

    init(logins names: [String] = ["lorelai"], now: String = "2027-01-14 10:40") async throws {
        store = try MailStore.inMemory()
        clock = try Self.clock(at: now)
        for (index, name) in names.enumerated() {
            let identity = ServerIdentity(serverURL: "https://cloud\(index).example.invalid", loginName: name)
            let login = try await store.ensureLogin(identity)
            let id = try #require(login.id)
            try await store.setMetaValue(
                #"["\#(Self.ownAddress)"]"#, forKey: MailStore.calendarOwnAddressesKey(loginId: id))
            logins.append(Login(id: id, identity: identity))
        }
    }

    @discardableResult
    func calendar(
        _ name: String, color: String? = "#0067A0", login: Int = 0, position: Int = 0,
        change: (inout CalendarRecord) -> Void = { _ in }
    ) async throws -> Int64 {
        var record = CalendarRecord(
            loginId: logins[login].id, url: "/remote.php/dav/calendars/\(logins[login].identity.loginName)/\(name)/",
            displayName: name, color: color, position: position, fetchedAt: 0)
        change(&record)
        return try #require(try await store.upsert(calendar: record).id)
    }

    /// - Parameter component: the lines between `BEGIN` and `END`, without `UID`.
    @discardableResult
    func add(
        _ uid: String, _ lines: [String], to calendar: Int64, component: String = "VEVENT", others: [[String]] = []
    ) async throws -> Int64 {
        try await Self.write(
            uid, lines, component: component, others: others, to: calendar, in: store, own: [Self.ownAddress])
    }

    @discardableResult
    static func write(
        _ uid: String, _ lines: [String], component: String, others: [[String]], to calendar: Int64,
        in store: MailStore, own: Set<String>
    ) async throws -> Int64 {
        let parts = ([lines] + others).flatMap { lines in
            ["BEGIN:\(component)", "UID:\(uid)", "DTSTAMP:20270101T000000Z"] + lines + ["END:\(component)"]
        }
        let ics = (["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//tests//EN"] + parts + ["END:VCALENDAR", ""])
            .joined(separator: "\r\n")
        let write = try #require(
            CalendarObjectWrite(
                calendar: try ICalendar.parse(ics), ics: ics, href: "\(uid).ics", etag: nil,
                ownAddresses: own))
        return try #require(try await store.upsert(calendarObjects: [write], calendarId: calendar).first)
    }

    func catalog() async -> CalendarCatalog {
        let catalog = CalendarCatalog(store: store)
        catalog.watch(logins.map { ($0.sessionId, $0.identity) })
        #expect(await waitUntil { catalog.isLoaded && catalog.logins.allSatisfy { !$0.addresses.isEmpty } })
        return catalog
    }

    func query(_ start: String, _ end: String, _ catalog: CalendarCatalog) throws -> CalendarEventsQuery {
        let grid = try GridFixture()
        return CalendarEventsQuery(
            interval: DateInterval(start: try grid.date(start), end: try grid.date(end)), timeZone: clock.timeZone,
            logins: catalog.logins)
    }

    /// What a surface showing that range would draw.
    func snapshot(
        _ start: String, _ end: String, options: CalendarDisplayOptions = .init()
    ) async throws -> CalendarEventsSnapshot {
        var query = try query(start, end, await catalog())
        query.options = options
        let range =
            Int64(query.interval.start.timeIntervalSince1970)..<Int64(query.interval.end.timeIntervalSince1970)
        let objects = try await store.calendarObjects(overlapping: range)
        return try #require(await CalendarExpander().snapshot(of: objects, for: query))
    }
}

extension CalendarEventsSnapshot {
    func item(_ title: String) throws -> CalendarGridItem {
        try #require(items.first { $0.title == title }, "no item called \(title)")
    }
}
