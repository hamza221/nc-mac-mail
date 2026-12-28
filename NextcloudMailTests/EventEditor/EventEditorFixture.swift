// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

extension EventEditorCenter {
    /// An editor over a mirror, whose edits are queued and never sent.
    convenience init(
        shell: CalendarShell, mirror: MailStore, now: Date? = nil,
        isShowingCalendar: @escaping () -> Bool = { false }
    ) {
        var services = EventEditorServices(
            store: mirror, clock: shell.clock, logins: { [weak shell] in shell?.catalog.logins ?? [] },
            writer: { _ in MutationQueue(store: mirror).calendar })
        if let now { services.now = { now } }
        self.init(shell: shell, services: services, isShowingCalendar: isShowingCalendar)
    }
}

/// A mirror with calendars, and the editor on its events. The clock is ``CalendarMirrorFixture``'s:
/// Thursday 14 January 2027, 10:40 in Berlin.
@MainActor
struct EventEditorFixture {
    var mirror: CalendarMirrorFixture
    let shell: CalendarShell
    let center: EventEditorCenter
    /// Dragonfly Inn, the default calendar.
    let inn: Int64
    let home: Int64

    static let me = CalendarMirrorFixture.ownAddress

    init(logins: [String] = ["lorelai"]) async throws {
        let mirror = try await CalendarMirrorFixture(logins: logins)
        self.mirror = mirror
        inn = try await mirror.calendar("Dragonfly Inn", position: 0) { $0.isDefaultSchedule = true }
        home = try await mirror.calendar("Personal", color: "#E9A227", position: 1)
        shell = CalendarShell(store: mirror.store, clock: mirror.clock)
        shell.catalog.watch(mirror.logins.map { ($0.sessionId, $0.identity) })
        center = EventEditorCenter(
            shell: shell, mirror: mirror.store, now: try GridFixture().date("2027-01-14 10:40"))
        shell.editor = center
        try await settleCatalog()
    }

    /// Waits until the catalogue has every calendar of the mirror.
    func settleCatalog() async throws {
        var count = 0
        for login in mirror.logins { count += try await mirror.store.calendars(loginId: login.id).count }
        let catalog = shell.catalog
        #expect(
            await waitUntil {
                catalog.isLoaded && catalog.logins.reduce(0) { $0 + $1.calendars.count } == count
                    && catalog.logins.allSatisfy { !$0.addresses.isEmpty }
            })
    }

    var services: EventEditorServices { center.services }
    var store: MailStore { mirror.store }

    func open(_ id: Int64, at slot: String = "20270114T090000Z") async throws -> EventEditorModel {
        try #require(
            try await EventEditorModel.existing(
                objectId: id, recurrenceID: ICalRecurrenceID(rawValue: slot), services: services))
    }

    func new(_ seed: EventSeed = EventSeed()) async throws -> EventEditorModel {
        try #require(
            try await EventEditorModel.new(seed, day: shell.clock.today, services: services))
    }

    func record(_ id: Int64) async throws -> CalendarObjectRecord {
        try #require(try await store.calendarObject(id: id))
    }

    func object(_ id: Int64) async throws -> ICalendar { try ICalendar.parse(try await record(id).ics) }

    /// Every object of a calendar.
    func objects(in calendar: Int64) async throws -> [CalendarObjectRecord] {
        try await store.calendarObjects(overlapping: Int64.min / 2..<Int64.max / 2).filter { $0.calendarId == calendar }
    }

    /// The first event in a calendar, read from its row.
    func event(in calendar: Int64) async throws -> ICalEvent {
        let row = try #require(try await objects(in: calendar).first)
        return try #require(try ICalendar.parse(row.ics).events.first)
    }

    func queued() async throws -> [PendingOperationRecord] {
        var rows: [PendingOperationRecord] = []
        for login in mirror.logins { rows += try await store.pendingOperations(loginId: login.id) }
        return rows
    }

    static func reading(_ text: String) throws -> Date {
        try #require(date(text))
    }

    private static func date(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: text)
    }
}

extension ICalComponent {
    var lineTexts: [String] { properties.map(\.serializedLine) }
}

extension ICalendar {
    var text: String { String(decoding: serialize(), as: UTF8.self) }
}
