// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import OSLog
import Observation

/// The calendar changes that wait for the user, live, with the event each one is about.
@MainActor
@Observable
final class CalendarConflicts {
    nonisolated struct Item: Identifiable, Equatable, Sendable {
        let conflict: CalendarConflict
        let loginId: Int64
        /// The event in the mirror. Nil when it is not there, for instance a deletion.
        let objectId: Int64?
        let calendar: CalendarRecord?

        /// Rows of different logins never share an id.
        var id: Int64 { conflict.id }
    }

    /// Oldest first.
    private(set) var items: [Item] = []

    private let store: MailStore
    @ObservationIgnored private let writer: @MainActor (_ loginId: Int64) -> CalendarWriter?
    @ObservationIgnored private var observation: Task<Void, Never>?

    init(store: MailStore, writer: @escaping @MainActor (_ loginId: Int64) -> CalendarWriter?) {
        self.store = store
        self.writer = writer
        observation = Task { [weak self] in
            do {
                for try await rows in store.observeLoginOperations() {
                    let new = await Self.items(in: rows, store: store)
                    guard let self else { return }
                    if new != items { items = new }
                }
            } catch {
                Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")
                    .error("conflict observation stopped: \(String(describing: error), privacy: .public)")
            }
        }
    }

    deinit { observation?.cancel() }

    func item(objectId: Int64) -> Item? { items.first { $0.objectId == objectId } }

    /// The sheet closes when the row is gone, so this returns once that is decided.
    func resolve(_ item: Item, keeping choice: CalendarConflict.Choice) async throws {
        guard let writer = writer(item.loginId) else { throw CalendarWriteErrors.notConnected }
        do {
            try await writer.resolve(item.conflict.id, loginId: item.loginId, keeping: choice)
        } catch CalendarWriteError.noSuchConflict {
            // Settled in another window, or by the next sync.
        }
    }

    /// Off the main actor: an import can leave hundreds of rows, and each one is JSON.
    @concurrent
    private nonisolated static func items(in rows: [PendingOperationRecord], store: MailStore) async -> [Item] {
        var items: [Item] = []
        for (loginId, rows) in Dictionary(grouping: rows, by: \.loginId) {
            // A parked row says why in `lastError`.
            guard let loginId, rows.contains(where: { $0.lastError != nil }) else { continue }
            for conflict in CalendarConflict.all(in: rows) {
                var item = Item(conflict: conflict, loginId: loginId, objectId: nil, calendar: nil)
                if let id = conflict.calendarId {
                    let object: CalendarObjectRecord? =
                        if let href = conflict.href {
                            try? await store.calendarObject(calendarId: id, href: href)
                        } else {
                            nil
                        }
                    item = Item(
                        conflict: conflict, loginId: loginId, objectId: object?.id,
                        calendar: (try? await store.calendar(id: id)) ?? nil)
                }
                items.append(item)
            }
        }
        return items.sorted { $0.id < $1.id }
    }
}

/// The two versions of a conflict as the times to choose from.
///
/// Date by date, because a conflict about one date of a series says nothing about the others: the
/// first date the two disagree on is shown, and the rest is a number.
nonisolated struct CalendarConflictVersions: Equatable {
    struct Side: Equatable {
        /// Nil: this side does not have the date any more.
        var range: CalendarGridRange?
        var note: String?
    }

    let title: String
    let mine: Side?
    let theirs: Side?

    init(_ conflict: CalendarConflict, zone: TimeZone) {
        let mine = conflict.mine.map { Self.parts(of: $0, zone: zone) }
        let theirs = conflict.theirs.map { Self.parts(of: $0, zone: zone) }
        title = (mine?.first ?? theirs?.first)?.title ?? ""

        let slots = ((mine ?? []) + (theirs ?? [])).map(\.slot)
        func part(_ parts: [Part]?, _ slot: String) -> Part? { parts?.first { $0.slot == slot } }
        var seen: Set<String> = []
        let different = slots.filter { slot in
            seen.insert(slot).inserted && part(mine, slot)?.schedule != part(theirs, slot)?.schedule
        }
        let slot = different.first ?? slots.first ?? ""
        let others = different.count - 1

        func side(_ parts: [Part]?) -> Side? {
            guard let parts else { return nil }
            let own = part(parts, slot)
            let other = part(parts == mine ? theirs : mine, slot)
            var notes: [String] = []
            if own == nil { notes.append(String(localized: "Not on this date")) }
            // The start is the same, so the difference is in what repeats.
            if let own, let other, own.range == other.range, own.schedule != other.schedule {
                notes.append(
                    own.repeats ? String(localized: "Repeats on other dates") : String(localized: "Does not repeat"))
            }
            if others > 0 {
                notes.append(
                    others == 1
                        ? String(localized: "and 1 more date") : String(localized: "and \(others) more dates"))
            }
            return Side(range: own?.range, note: notes.isEmpty ? nil : notes.joined(separator: ", "))
        }
        self.mine = side(mine)
        self.theirs = side(theirs)
    }

    /// The series, or one date changed on its own.
    private struct Part: Equatable {
        let slot: String
        let title: String
        let range: CalendarGridRange?
        let repeats: Bool
        /// Every line about when it happens.
        let schedule: [String]
    }

    private static let repeating = ["RRULE", "RDATE", "EXDATE"]

    private static func parts(of calendar: ICalendar, zone: TimeZone) -> [Part] {
        calendar.root.components
            .filter { ["VEVENT", "VTODO"].contains($0.name.uppercased()) }
            .map { component in
                var single = component
                for name in repeating + ["RECURRENCE-ID"] { single.removeProperties(name) }
                var alone = calendar
                alone.root.components = calendar.timezones + [single]
                let first = alone.occurrences(in: .distantPast ..< .distantFuture, displayZone: zone).occurrences.first
                // Told apart by the moment: one client writes a date in UTC, the other in local time.
                let slot = component.property("RECURRENCE-ID").flatMap { id -> String? in
                    var named = ICalComponent(name: "VEVENT")
                    named.addProperty(
                        DirectoryProperty(name: "DTSTART", parameters: id.parameters, value: id.rawValue))
                    let time = ICalEvent(component: named).start
                    return time.flatMap { calendar.date(of: $0, displayZone: zone) }.map {
                        String($0.timeIntervalSince1970)
                    }
                }
                return Part(
                    slot: slot ?? "", title: CalendarChanges.title(CalendarEvent.Details(component)),
                    range: first.map { CalendarGridRange(start: $0.start, end: $0.end, isAllDay: $0.isAllDay) },
                    repeats: component.property("RRULE") != nil || component.property("RDATE") != nil,
                    schedule: (["DTSTART", "DTEND", "DURATION", "DUE"] + repeating).flatMap {
                        component.properties($0).map(\.serializedLine).sorted()
                    })
            }
    }
}
