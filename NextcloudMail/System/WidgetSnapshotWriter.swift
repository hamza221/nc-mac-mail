// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import NextcloudUI
import OSLog

/// Writes `widget-snapshot.json` into the app group and asks WidgetKit to reload (ADR-0071).
///
/// Fed by the inbox and calendar observations in `SystemIntegration`: every value is a sync pass (or a
/// local triage write) that touched inbox rows or events. It writes only when the lists the widgets
/// draw actually changed — a flag the widgets do not show changes nothing — so an idle
/// mirror never wakes WidgetKit.
actor WidgetSnapshotWriter {
    private let fileURL: URL
    private let reload: @Sendable () -> Void
    private let now: @Sendable () -> Date
    private var last: WidgetSnapshot?

    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "widgets")

    /// - Parameter reload: `WidgetCenter.shared.reloadAllTimelines()` in the app.
    init(
        fileURL: URL,
        reload: @escaping @Sendable () -> Void,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fileURL = fileURL
        self.reload = reload
        self.now = now
        // What a previous launch wrote, so an unchanged mirror does not rewrite it.
        last = WidgetSnapshot.read(from: fileURL)
    }

    /// - Parameters:
    ///   - important: the inboxes' Important rows, newest first.
    ///   - unread: the inboxes' unread rows, in any order; sorted here.
    ///   - unreadCount: all of them; nil when `unread` is all of them.
    /// - Returns: whether the file was written.
    @discardableResult
    func update(important: [MessageRow], unread: [MessageRow], unreadCount: Int? = nil) -> Bool {
        let mail = Self.snapshot(important: important, unread: unread, at: now())
        return write {
            $0.important = mail.important
            $0.unread = mail.unread
            $0.unreadCount = unreadCount ?? mail.unreadCount
        }
    }

    /// The other half of the file. Each half keeps what the other one wrote.
    ///
    /// - Parameter fixedZone: the zone the user chose for the calendar, if it is not the Mac's.
    @discardableResult
    func update(events: [WidgetSnapshot.Event], fixedZone: String? = nil) -> Bool {
        write {
            $0.events = Array(events.prefix(WidgetSnapshot.eventCap))
            $0.timeZone = fixedZone
        }
    }

    private func write(_ change: (inout WidgetSnapshot) -> Void) -> Bool {
        var snapshot = last ?? .empty
        change(&snapshot)
        snapshot.writtenAt = Int64(now().timeIntervalSince1970)
        if let last, last.hasSameItems(as: snapshot) { return false }
        do {
            try snapshot.write(to: fileURL)
            last = snapshot
            reload()
            return true
        } catch {
            Self.logger.error("widget snapshot not written: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    nonisolated static func snapshot(important: [MessageRow], unread: [MessageRow], at date: Date) -> WidgetSnapshot {
        let newestFirst: (MessageRow, MessageRow) -> Bool = { ($0.sentAt, $0.id) > ($1.sentAt, $1.id) }
        return WidgetSnapshot(
            writtenAt: Int64(date.timeIntervalSince1970),
            important: important.sorted(by: newestFirst).map(item),
            unread: unread.filter { !$0.isSeen }.sorted(by: newestFirst).map(item)
        )
    }

    private nonisolated static func item(_ row: MessageRow) -> WidgetSnapshot.Item {
        let subject = row.subject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return WidgetSnapshot.Item(
            id: row.id,
            subject: subject.isEmpty ? String(localized: "No subject") : subject,
            sender: row.senderName ?? row.senderEmail ?? "",
            sentAt: row.sentAt,
            isUnread: !row.isSeen
        )
    }
}

nonisolated extension WidgetSnapshot.Event {
    /// Nil for a task, a cancelled event, or one the user declined.
    init?(_ entry: CalendarEventEntry, timeZone: TimeZone) {
        let event = entry.event
        guard event.details.kind == .event, event.details.status != .cancelled, entry.ownAnswer != .declined else {
            return nil
        }
        func seconds(_ date: Date) -> Int64 {
            Int64(
                event.isAllDay
                    ? CivilDay(date, in: timeZone).start(in: .gmt).timeIntervalSince1970
                    : date.timeIntervalSince1970)
        }
        self.init(
            objectId: event.objectId, recurrenceID: event.recurrenceID.rawValue,
            title: event.details.title.allSatisfy(\.isWhitespace)
                ? String(localized: "Untitled event") : event.details.title,
            location: event.details.location?.split(whereSeparator: \.isNewline).joined(separator: ", "),
            start: seconds(event.start), end: seconds(event.end), isAllDay: event.isAllDay,
            color: Self.hex(event.details.color ?? entry.calendar.color), calendar: entry.calendar.name)
    }

    static func hex(_ color: NCRGB) -> String {
        "#" + [color.red, color.green, color.blue].map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
    }
}
