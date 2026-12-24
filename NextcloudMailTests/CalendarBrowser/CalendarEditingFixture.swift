// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// A calendar one can change: a mirror, the shell over it, and the login's real queue with nobody
/// sending from it. What a drag queued is read back from the queue row and the mirror.
@MainActor
struct CalendarEditingFixture {
    let mirror: CalendarMirrorFixture
    let shell: CalendarShell
    let grid: GridFixture
    let calendar: Int64

    init(now: String = "2027-01-14 10:40", change: (inout CalendarRecord) -> Void = { _ in }) async throws {
        mirror = try await CalendarMirrorFixture(now: now)
        grid = try GridFixture()
        calendar = try await mirror.calendar("Personal") {
            $0.supportsTasks = true
            change(&$0)
        }
        shell = CalendarShell(store: mirror.store, clock: mirror.clock)
        let queue = MutationQueue(store: mirror.store)
        shell.writer = { _ in queue.calendar }
        shell.catalog.watch(mirror.logins.map { ($0.sessionId, $0.identity) })
        let shell = shell
        #expect(await waitUntil { shell.catalog.logins.allSatisfy { !$0.addresses.isEmpty && !$0.calendars.isEmpty } })
    }

    var login: Int64 { mirror.logins[0].id }

    func changes(besideMail: Bool = false) -> CalendarChanges {
        CalendarChanges(shell: shell, isBesideMail: besideMail, noticeLife: .seconds(600))
    }

    /// What is on screen in the fortnight around the clock's day.
    func snapshot() async throws -> CalendarEventsSnapshot {
        let query = CalendarEventsQuery(
            interval: DateInterval(start: try grid.date("2027-01-01"), end: try grid.date("2027-03-01")),
            timeZone: shell.clock.timeZone, logins: shell.catalog.logins)
        let objects = try await mirror.store.calendarObjects(overlapping: 0..<4_000_000_000)
        return try #require(await CalendarExpander().snapshot(of: objects, for: query))
    }

    /// The occurrence of `title` that starts then.
    func event(_ title: String, _ start: String? = nil) async throws -> (CalendarEventEntry, CalendarGridItem) {
        let snapshot = try await snapshot()
        let date = try start.map(grid.date)
        let item = try #require(
            snapshot.items.first { $0.title == title && (date == nil || $0.start == date) },
            "no \(title) at \(start ?? "any time")")
        return (try #require(snapshot.entries[item.id]), item)
    }

    /// Drags `title` from one time to another.
    func drag(
        _ title: String, _ start: String? = nil, to range: CalendarGridRange, isResize: Bool = false,
        in changes: CalendarChanges
    ) async throws {
        let (entry, item) = try await event(title, start)
        await changes.change(entry, item: item, to: range, isResize: isResize)
    }

    func rows() async throws -> [PendingOperationRecord] { try await mirror.store.pendingOperations(loginId: login) }

    /// The text of a queued row's body, and of the new objects of a split.
    func queued() async throws -> [(kind: String, body: ICalendar?, created: [ICalendar])] {
        try await rows().map { row in
            let json = try #require(
                try JSONSerialization.jsonObject(with: Data(row.payloadJSON.utf8)) as? [String: Any])
            let dav = try #require(json["dav"] as? [String: Any])
            let created = (dav["created"] as? [[String: Any]] ?? []).compactMap { $0["body"] as? String }
            return (row.kind, try (dav["body"] as? String).map(ICalendar.parse), try created.map(ICalendar.parse))
        }
    }

    func stored(_ uid: String) async throws -> ICalendar {
        let row = try #require(try await mirror.store.calendarObjects(uid: uid, loginId: login).first)
        return try ICalendar.parse(row.ics)
    }

    /// The starts of everything in the mirror, on the clock in Berlin.
    func starts(_ title: String) async throws -> [String] {
        let format = Date.ISO8601FormatStyle(timeZone: shell.clock.timeZone).year().month().day()
            .dateTimeSeparator(.space).time(includingFractionalSeconds: false)
        return try await snapshot().items.filter { $0.title == title }.map(\.start).sorted()
            .map { String($0.formatted(format).prefix(16)) }
    }
}

extension ICalendar {
    /// Lines of one component, by name.
    func lines(_ names: String..., at index: Int = 0) -> [String] {
        guard root.components.indices.contains(index) else { return [] }
        return names.flatMap { root.components[index].properties($0).map(\.serializedLine) }
    }
}

/// `waitUntil` for a condition that reads the mirror.
@MainActor
func eventually(_ condition: @MainActor () async throws -> Bool, limit: Duration = .seconds(10)) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: limit)
    while clock.now < deadline {
        if (try? await condition()) == true { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return false
}
