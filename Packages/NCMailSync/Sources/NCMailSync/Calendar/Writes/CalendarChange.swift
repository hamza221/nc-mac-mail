// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
public import NCMailCore
internal import NCMailNet
public import NCMailStore

/// What to change on a calendar. Nil leaves a field alone.
public struct CalendarChange: Codable, Sendable, Equatable {
    /// A default reminder, or none. Its own type because nil already means "leave it".
    public enum Reminder: Codable, Sendable, Hashable {
        case none
        /// Seconds from the start, negative for before.
        case seconds(Int)

        var seconds: Int? {
            if case .seconds(let value) = self { value } else { nil }
        }
    }

    public var name: String?
    /// `#RRGGBB` or `#RRGGBBAA`.
    public var color: String?
    public var order: Int?
    /// Shown, here and in the web client.
    public var isEnabled: Bool?
    /// "Never show me as busy".
    public var isTransparent: Bool?
    public var isMuted: Bool?
    public var defaultAlarmPartDay: Reminder?
    public var defaultAlarmFullDay: Reminder?

    public init(
        name: String? = nil,
        color: String? = nil,
        order: Int? = nil,
        isEnabled: Bool? = nil,
        isTransparent: Bool? = nil,
        isMuted: Bool? = nil,
        defaultAlarmPartDay: Reminder? = nil,
        defaultAlarmFullDay: Reminder? = nil
    ) {
        self.name = name
        self.color = color
        self.order = order
        self.isEnabled = isEnabled
        self.isTransparent = isTransparent
        self.isMuted = isMuted
        self.defaultAlarmPartDay = defaultAlarmPartDay
        self.defaultAlarmFullDay = defaultAlarmFullDay
    }

    func merging(_ later: CalendarChange) -> CalendarChange {
        CalendarChange(
            name: later.name ?? name,
            color: later.color ?? color,
            order: later.order ?? order,
            isEnabled: later.isEnabled ?? isEnabled,
            isTransparent: later.isTransparent ?? isTransparent,
            isMuted: later.isMuted ?? isMuted,
            defaultAlarmPartDay: later.defaultAlarmPartDay ?? defaultAlarmPartDay,
            defaultAlarmFullDay: later.defaultAlarmFullDay ?? defaultAlarmFullDay)
    }

    /// `calendar` with these changes. A list pass uses it for a calendar with a waiting change:
    /// everything else is the server's.
    public func applied(to calendar: CalendarRecord) -> CalendarRecord {
        var row = calendar
        if let name { row.displayName = name }
        if let color { row.color = color }
        if let order { row.position = order }
        if let isEnabled { row.isEnabled = isEnabled }
        if let isTransparent { row.isTransparent = isTransparent }
        if let isMuted { row.isMuted = isMuted }
        if let defaultAlarmPartDay { row.defaultAlarmPartDay = defaultAlarmPartDay.seconds }
        if let defaultAlarmFullDay { row.defaultAlarmFullDay = defaultAlarmFullDay.seconds }
        return row
    }

    /// `calendar` with the fields this changed put back to what `before` had. The others may
    /// have been synced since, and stay.
    func reverted(on calendar: CalendarRecord, to before: CalendarRecord) -> CalendarRecord {
        var row = calendar
        if name != nil { row.displayName = before.displayName }
        if color != nil { row.color = before.color }
        if order != nil { row.position = before.position }
        if isEnabled != nil { row.isEnabled = before.isEnabled }
        if isTransparent != nil { row.isTransparent = before.isTransparent }
        if isMuted != nil { row.isMuted = before.isMuted }
        if defaultAlarmPartDay != nil { row.defaultAlarmPartDay = before.defaultAlarmPartDay }
        if defaultAlarmFullDay != nil { row.defaultAlarmFullDay = before.defaultAlarmFullDay }
        return row
    }
}

extension CalendarChange {
    init(_ listed: RemoteCalendar) {
        func reminder(_ seconds: Int?) -> Reminder { seconds.map(Reminder.seconds) ?? .none }
        self.init(
            name: listed.displayName, color: listed.color, order: listed.order, isEnabled: listed.isEnabled,
            isTransparent: listed.isTransparent, isMuted: listed.isMuted,
            defaultAlarmPartDay: reminder(listed.defaultAlarmPartDay),
            defaultAlarmFullDay: reminder(listed.defaultAlarmFullDay))
    }

    /// The fields of this, the values from before, that a calendar still has a value of ours in.
    func undoing(_ attempted: [CalendarChange], on current: CalendarChange) -> CalendarChange {
        func undo<Value: Equatable>(_ field: KeyPath<CalendarChange, Value?>) -> Value? {
            guard let value = current[keyPath: field], attempted.contains(where: { $0[keyPath: field] == value })
            else { return nil }
            return self[keyPath: field] == value ? nil : self[keyPath: field]
        }
        return CalendarChange(
            name: undo(\.name), color: undo(\.color), order: undo(\.order), isEnabled: undo(\.isEnabled),
            isTransparent: undo(\.isTransparent), isMuted: undo(\.isMuted),
            defaultAlarmPartDay: undo(\.defaultAlarmPartDay), defaultAlarmFullDay: undo(\.defaultAlarmFullDay))
    }

    /// What the fields this changed were in `before`. A colour or a name the
    /// calendar did not have cannot be taken away again, and stays.
    func original(in before: CalendarRecord) -> CalendarChange {
        func reminder(_ seconds: Int?) -> Reminder { seconds.map(Reminder.seconds) ?? .none }
        return CalendarChange(
            name: name.flatMap { _ in before.displayName },
            color: color.flatMap { _ in before.color },
            order: order.map { _ in before.position },
            isEnabled: isEnabled.map { _ in before.isEnabled },
            isTransparent: isTransparent.map { _ in before.isTransparent },
            isMuted: isMuted.map { _ in before.isMuted },
            defaultAlarmPartDay: defaultAlarmPartDay.map { _ in reminder(before.defaultAlarmPartDay) },
            defaultAlarmFullDay: defaultAlarmFullDay.map { _ in reminder(before.defaultAlarmFullDay) })
    }
}

/// Ties the two halves of a copy to another login together: the delete waits until the copy has
/// arrived, and discarding one discards the other.
struct CalendarTransfer: Codable, Sendable, Equatable {
    var token: String
    /// The login that holds the other half.
    var partnerLoginId: Int64
    /// On the delete: the copy has arrived. Written by the copy's own drainer, because a copy
    /// that is merely no longer waiting may as well have been thrown away.
    var isCopied = false
}

/// A calendar write that waits for the user, with both versions to show (ADR-0144).
public struct CalendarConflict: Sendable, Equatable, Identifiable {
    public enum Reason: String, Codable, Sendable {
        /// Both sides changed when it happens.
        case time
        /// Edited here and deleted on the server.
        case deleted
        /// The server's copy changed again while the merged one was being sent.
        case changedAgain
        /// Another object of that calendar is the same event.
        case duplicate
        /// The server will not take it: the calendar is read-only now, or is gone.
        case refused
    }

    public enum Choice: Sendable {
        case mine
        case theirs
    }

    public var id: Int64
    public var reason: Reason
    public var kind: OperationKind
    /// Where the event is in the mirror.
    public var calendarId: Int64?
    public var href: String?
    /// What the user made. Nil for a deletion.
    public var mine: ICalendar?
    /// What the server has. Nil when it has none, or was not asked.
    public var theirs: ICalendar?

    /// The conflicts among a login's queue rows: `store.observePendingOperations(loginId:)` in,
    /// what to mark in the calendar out.
    public static func all(in rows: [PendingOperationRecord]) -> [CalendarConflict] {
        OperationCollapse.collapse(rows).compactMap { item in
            guard let dav = item.payload.dav, let stop = dav.conflict, item.isParked else { return nil }
            func parse(_ text: String?) -> ICalendar? { text.flatMap { try? ICalendar.parse($0) } }
            return CalendarConflict(
                id: item.id, reason: stop.reason, kind: item.kind, calendarId: dav.currentCalendarId,
                href: dav.currentHref, mine: parse(dav.body), theirs: parse(stop.serverBody))
        }
    }
}

/// Why a row was parked and what the server had then, kept in the row.
struct CalendarStop: Error, Codable, Sendable, Equatable {
    var reason: CalendarConflict.Reason
    var serverHref: String?
    var serverBody: String?
    var serverETag: String?

    /// `pendingOperation.lastError`.
    var marker: String { reason == .refused ? Self.refusedMarker : DAVWrite.conflictMarker }

    static let refusedMarker = "refused"
}

/// Why a calendar edit was not queued. Nothing was changed.
public enum CalendarWriteError: Error, Sendable, Equatable {
    case noSuchCalendar
    /// The object is not in the mirror any more.
    case noSuchObject
    case readOnly
    /// The calendar does not take events, or does not take tasks.
    case unsupportedComponent
    /// The object holds no event and no task.
    case nothingToSave
    /// The event was moved elsewhere while it was being edited. The editor still has the user's
    /// input and can show both.
    case changedSinceOpened
    /// A split cannot be undone: the later dates were changed since, and that would be lost.
    case laterDatesChanged
    /// Moving an event with attendees to another login would cancel it for all of them.
    case hasAttendees
    /// None of the user's addresses is on the invitation.
    case notInvited
    /// That row is not waiting for a decision.
    case noSuchConflict
}
