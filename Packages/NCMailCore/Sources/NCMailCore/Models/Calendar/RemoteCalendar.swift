// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

/// What one calendar home holds: the login's own, or a delegator's.
public struct CalendarHome: Sendable, Hashable {
    public var url: URL
    /// Own, shared, birthday, app-made and subscribed calendars, in the server's order.
    public var calendars: [RemoteCalendar] = []
    public var deletedCalendars: [RemoteCalendar] = []
    public var scheduleInbox: URL?
    /// Where free/busy questions go.
    public var scheduleOutbox: URL?
    public var trashBin: CalendarTrashBin?

    public init(url: URL) {
        self.url = url
    }
}

public struct CalendarTrashBin: Sendable, Hashable {
    public var url: URL
    /// How long the server keeps what is in it. Zero means the administrator switched the
    /// trash bin off and every delete is final.
    public var retention: Duration?

    public init(url: URL, retention: Duration?) {
        self.url = url
        self.retention = retention
    }
}

/// One calendar as the server describes it.
///
/// **Nil means the server did not answer the property, and nothing more.** "Not set" and
/// "this server has never heard of it" are the same 404, so a nil here never decides whether
/// a control is shown: ``ServerFeature`` does.
public struct RemoteCalendar: Sendable, Hashable {
    public var url: URL
    public var displayName: String?
    /// Compared with the stored one to skip a calendar that has not changed.
    public var syncToken: String?
    /// `principals/users/alice`. Someone else's for a calendar shared with the login.
    public var ownerPrincipal: String?
    public var ownerDisplayName: String?
    /// Whether events can be created and changed. The birthday calendar and subscriptions
    /// cannot, and say so only through the privileges.
    public var canWrite: Bool?
    /// `VEVENT`, `VTODO`… Nil means all of them (RFC 4791 §5.2.3).
    public var components: Set<String>?
    /// `#RRGGBB` or `#RRGGBBAA`.
    public var color: String?
    public var order: Int?
    /// Shown or hidden in the web client's list, where unset counts as shown.
    public var isEnabled: Bool?
    /// A whole `VCALENDAR` holding one `VTIMEZONE`.
    public var timeZone: String?
    /// "Never show me as busy".
    public var isTransparent: Bool?
    /// Empty when shared with nobody. The owner is never in it.
    public var shares: [CalendarShare]?
    public var canBeShared: Bool?
    public var canBePublished: Bool?
    /// The public DAV address; its last path component is the token of the web page. Nil when
    /// the calendar is not published.
    public var publishURL: URL?
    public var isSubscription = false
    /// Where a subscription comes from.
    public var source: URL?
    /// An iCalendar duration such as `P1D`.
    public var refreshRate: String?
    /// Seconds from the start of an event with a time, negative for before.
    public var defaultAlarmPartDay: Int?
    /// Seconds from midnight at the start of an all-day event.
    public var defaultAlarmFullDay: Int?
    /// Reminders switched off for the whole calendar.
    public var isMuted: Bool?
    /// Set only for a calendar in the trash.
    public var deletedAt: Date?

    public init(url: URL) {
        self.url = url
    }
}

/// Somebody a calendar is shared with, or an address book: the server treats both alike.
public struct CalendarShare: Codable, Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case user, group, team, remoteUser
    }

    /// `principal:principals/users/alice`, the form sharing and unsharing want back.
    public var principal: String
    public var displayName: String?
    public var canWrite: Bool

    public init(principal: String, displayName: String?, canWrite: Bool) {
        self.principal = principal
        self.displayName = displayName
        self.canWrite = canWrite
    }

    /// Nil for a kind of sharee this version does not know.
    public var kind: Kind? {
        switch principal.split(separator: "/").dropFirst().first {
        case "users": .user
        case "groups": .group
        case "circles": .team
        case "remote-users": .remoteUser
        default: nil
        }
    }
}

/// An event or task in the trash bin.
public struct TrashedCalendarObject: Sendable, Hashable {
    /// Its address in the trash, not the one it had. Restore and permanent delete take this.
    public var url: URL
    public var calendarData: String
    /// The calendar it was deleted from, as named in the login's home.
    public var calendarURI: String
    /// The same calendar as its owner names it.
    public var sourceCalendarURI: String?
    /// `principals/users/alice`: whose calendar that is.
    public var ownerPrincipal: String?
    /// Set when it was deleted by a delegate or from a delegated calendar.
    public var delegator: String?
    public var deletedAt: Date?

    public init(
        url: URL,
        calendarData: String,
        calendarURI: String,
        sourceCalendarURI: String?,
        ownerPrincipal: String?,
        delegator: String?,
        deletedAt: Date?
    ) {
        self.url = url
        self.calendarData = calendarData
        self.calendarURI = calendarURI
        self.sourceCalendarURI = sourceCalendarURI
        self.ownerPrincipal = ownerPrincipal
        self.delegator = delegator
        self.deletedAt = deletedAt
    }
}
