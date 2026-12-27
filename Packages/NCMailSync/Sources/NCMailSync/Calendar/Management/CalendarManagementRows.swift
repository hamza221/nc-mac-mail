// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailCore
public import NCMailStore

/// The `serverResult` rows of calendar management (ADR-0067). Only ``CalendarManager`` writes them, and
/// only from an answer: a failure is its command's outcome, and the last answer stays.
public enum CalendarManagementRow {
    /// `[CalendarSharee]`, by the text searched for.
    public static let sharees = "calendarSharees"
    /// ``CalendarTrash``, under ``onlyKey``.
    public static let trash = "calendarTrash"
    /// `[CalendarDelegate]`, under ``onlyKey``.
    public static let delegates = "calendarDelegates"
    public static let onlyKey = "all"
}

extension ServerResultRecord {
    /// What the server said, or nil when the row cannot be read, which counts as not asked yet.
    public func answer<Value: Decodable>(as type: Value.Type) -> Value? {
        guard case .ready(let data)? = try? ServerResultPayload(payloadJSON: payloadJSON) else { return nil }
        return try? data.decode(type)
    }
}

extension CalendarRecord {
    public var shares: [CalendarShare] {
        (try? JSONDecoder().decode([CalendarShare].self, from: Data(sharesJSON.utf8))) ?? []
    }
}

/// Somebody a calendar can be shared with, or handed to.
public struct CalendarSharee: Codable, Sendable, Hashable, Identifiable {
    /// `principal:principals/users/alice`, the form sharing wants.
    public var principal: String
    /// Their address on the DAV server, for delegation. Only a user of this server has one.
    public var url: URL?
    public var name: String
    public var email: String?

    public var id: String { principal }
    public var kind: CalendarShare.Kind? {
        CalendarShare(principal: principal, displayName: nil, canWrite: false).kind
    }

    public init(principal: String, url: URL? = nil, name: String, email: String? = nil) {
        self.principal = principal
        self.url = url
        self.name = name
        self.email = email
    }
}

/// Somebody who may act for the login.
public struct CalendarDelegate: Codable, Sendable, Hashable, Identifiable {
    public var url: URL
    public var name: String
    public var email: String?
    public var access: DelegateAccess

    public var id: URL { url }

    public init(url: URL, name: String, email: String?, access: DelegateAccess) {
        self.url = url
        self.name = name
        self.email = email
        self.access = access
    }
}

/// What the login's trash bin holds.
public struct CalendarTrash: Codable, Sendable, Hashable {
    /// After how many days the server deletes what is in it. Zero: the trash bin is switched off. Nil:
    /// the server did not say.
    public var retentionDays: Int?
    /// Nil on a server without one.
    public var bin: URL?
    public var items: [Item]

    public init(retentionDays: Int?, bin: URL?, items: [Item]) {
        self.retentionDays = retentionDays
        self.bin = bin
        self.items = items
    }

    public var isOff: Bool { retentionDays == 0 || bin == nil }

    public struct Item: Codable, Sendable, Hashable, Identifiable {
        public enum Kind: String, Codable, Sendable {
            case calendar, event, task
        }

        /// Its address in the trash.
        public var url: URL
        public var kind: Kind
        public var title: String?
        /// A deleted calendar's own.
        public var color: String?
        /// Local id of the calendar it was deleted from, while the mirror has that.
        public var calendarId: Int64?
        /// When the first occurrence is. For all day the midnight in GMT that begins the day.
        public var start: Date?
        public var isAllDay: Bool
        public var deletedAt: Date?
        /// A deleted calendar the login may bring back. What came from a calendar is decided by the
        /// rights on that calendar.
        public var canChange: Bool

        public var id: URL { url }

        public init(
            url: URL, kind: Kind, title: String?, color: String? = nil, calendarId: Int64? = nil, start: Date? = nil,
            isAllDay: Bool = false, deletedAt: Date? = nil, canChange: Bool = true
        ) {
            self.url = url
            self.kind = kind
            self.title = title
            self.color = color
            self.calendarId = calendarId
            self.start = start
            self.isAllDay = isAllDay
            self.deletedAt = deletedAt
            self.canChange = canChange
        }
    }
}
