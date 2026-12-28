// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// `widget-snapshot.json`: everything the widgets know (ADR-0071).
///
/// The app writes it (`WidgetSnapshotWriter`); the widget extension only decodes it. It
/// holds subjects and senders, titles and places of events, and the local ids a tap opens — no
/// address, no preview, no body — and never more than ``cap`` messages per list and
/// ``eventCap`` events.
nonisolated struct WidgetSnapshot: Codable, Equatable, Sendable {
    nonisolated struct Item: Codable, Equatable, Sendable, Identifiable {
        /// Local `message.id`; the widget's link is `ncmail://message/<id>`.
        var id: Int64
        var subject: String
        /// The sender's display name, else their address — whichever the list row shows.
        var sender: String
        /// Unix seconds.
        var sentAt: Int64
        var isUnread: Bool

        init(id: Int64, subject: String, sender: String, sentAt: Int64, isUnread: Bool) {
            self.id = id
            self.subject = subject
            self.sender = sender
            self.sentAt = sentAt
            self.isUnread = isUnread
        }

        /// The row as the widget's link says it: what the unread dot and the sender's weight
        /// show, in words.
        var accessibleName: String {
            isUnread
                ? String(localized: "Unread, \(sender), \(subject)")
                : String(localized: "\(sender), \(subject)")
        }
    }

    /// One occurrence of an event.
    nonisolated struct Event: Codable, Equatable, Sendable, Identifiable {
        var objectId: Int64
        var recurrenceID: String
        var title: String
        var location: String?
        /// Unix seconds. For an all-day event the midnight of its day as if in UTC, because a day
        /// is not a moment: the widget puts it into the zone the Mac is in then.
        var start: Int64
        /// Exclusive.
        var end: Int64
        var isAllDay: Bool
        /// `#RRGGBB`.
        var color: String
        var calendar: String

        var id: String { "\(objectId)/\(recurrenceID)" }

        func interval(in calendar: Calendar) -> DateInterval {
            func date(_ seconds: Int64) -> Date {
                let date = Date(timeIntervalSince1970: TimeInterval(seconds))
                guard isAllDay else { return date }
                var utc = Calendar(identifier: .gregorian)
                utc.timeZone = .gmt
                var local = utc
                local.timeZone = calendar.timeZone
                let day = utc.dateComponents([.year, .month, .day], from: date)
                return local.date(from: day).map(local.startOfDay(for:)) ?? date
            }
            let from = date(start)
            return DateInterval(start: from, end: max(from, date(end)))
        }
    }

    static let fileName = "widget-snapshot.json"
    /// ADR-0071: at most seven Important and seven Unread inbox items.
    static let cap = 7
    /// More than a widget shows, because it goes on dropping what is over while the app is closed.
    static let eventCap = 20
    static let currentVersion = 1

    var version: Int
    /// Unix seconds; not part of what decides whether a write is needed.
    var writtenAt: Int64
    var important: [Item]
    var unread: [Item]
    /// Unread messages in every inbox, of which ``unread`` has the newest.
    var unreadCount: Int
    /// By start. Files of version 1.0 have none, and both versions can read the other's.
    var events: [Event]
    /// The zone the user chose for the calendar. Nil: the Mac's, wherever it is by then.
    var timeZone: String?

    /// Caps both lists, so no caller can write more than ADR-0071 allows.
    init(
        writtenAt: Int64, important: [Item], unread: [Item], unreadCount: Int? = nil, events: [Event] = [],
        timeZone: String? = nil
    ) {
        version = Self.currentVersion
        self.writtenAt = writtenAt
        self.important = Array(important.prefix(Self.cap))
        self.unread = Array(unread.prefix(Self.cap))
        self.unreadCount = unreadCount ?? unread.count
        self.events = Array(events.prefix(Self.eventCap))
        self.timeZone = timeZone
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        writtenAt = try container.decode(Int64.self, forKey: .writtenAt)
        important = try container.decode([Item].self, forKey: .important)
        unread = try container.decode([Item].self, forKey: .unread)
        unreadCount = try container.decodeIfPresent(Int.self, forKey: .unreadCount) ?? unread.count
        events = try container.decodeIfPresent([Event].self, forKey: .events) ?? []
        timeZone = try container.decodeIfPresent(String.self, forKey: .timeZone)
    }

    /// The system's calendar, in the zone the user chose.
    func calendar(_ system: Calendar) -> Calendar {
        guard let zone = timeZone.flatMap(TimeZone.init(identifier:)) else { return system }
        var calendar = system
        calendar.timeZone = zone
        return calendar
    }

    static let empty = WidgetSnapshot(writtenAt: 0, important: [], unread: [])

    /// Same lists, whenever written.
    func hasSameItems(as other: WidgetSnapshot) -> Bool {
        important == other.important && unread == other.unread && unreadCount == other.unreadCount
            && events == other.events && timeZone == other.timeZone
    }

    /// `<container>/widget-snapshot.json`.
    static func url(in container: URL) -> URL {
        container.appendingPathComponent(fileName, isDirectory: false)
    }

    /// Nil when there is no file yet or it is not one this version reads.
    static func read(from url: URL) -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: url),
            let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data),
            snapshot.version == currentVersion
        else { return nil }
        return snapshot
    }

    /// Atomically, owner-read/write only (0600): the file holds subjects and senders, and
    /// nothing but this user's own processes has any business reading it.
    func write(to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
