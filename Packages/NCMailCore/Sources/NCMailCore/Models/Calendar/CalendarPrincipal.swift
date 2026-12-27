// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

/// A user, group, room or resource as the calendar server knows them.
public struct CalendarPrincipal: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case individual = "INDIVIDUAL"
        case group = "GROUP"
        case resource = "RESOURCE"
        case room = "ROOM"
    }

    public var url: URL
    /// `principal:principals/users/alice`, for sharing a calendar with them.
    public var sharee: String
    public var displayName: String?
    public var kind: Kind?
    /// Every email address invitations to them may use. Hidden, and so empty, for other
    /// people whose address the server does not disclose.
    public var addresses: [String] = []
    public var email: String?
    public var language: String?
    public var calendarHome: URL?
    public var scheduleInbox: URL?
    public var scheduleOutbox: URL?
    /// Where invitations land.
    public var defaultCalendar: URL?
    public var room: RoomDetails?

    public init(url: URL, sharee: String) {
        self.url = url
        self.sharee = sharee
    }
}

public struct RoomDetails: Sendable, Hashable {
    public var type: String?
    public var seatingCapacity: Int?
    public var buildingName: String?
    public var buildingAddress: String?
    public var buildingStory: String?
    public var roomNumber: String?
    /// `PHONE`, `VIDEO-CONFERENCING`, `WHITEBOARD`…, whatever the room backend uses.
    public var features: [String]

    public init(
        type: String?,
        seatingCapacity: Int?,
        buildingName: String?,
        buildingAddress: String?,
        buildingStory: String?,
        roomNumber: String?,
        features: [String]
    ) {
        self.type = type
        self.seatingCapacity = seatingCapacity
        self.buildingName = buildingName
        self.buildingAddress = buildingAddress
        self.buildingStory = buildingStory
        self.roomNumber = roomNumber
        self.features = features
    }
}

/// What a room has to offer. Everything given has to match.
public struct RoomSearch: Sendable, Hashable {
    public var name: String?
    public var minimumCapacity: Int?
    public var features: [String]
    public var type: String?

    public init(name: String? = nil, minimumCapacity: Int? = nil, features: [String] = [], type: String? = nil) {
        self.name = name
        self.minimumCapacity = minimumCapacity
        self.features = features
        self.type = type
    }
}

/// The two principal collections that can be listed whole.
public enum CalendarPrincipalCollection: String, Sendable {
    case rooms = "calendar-rooms"
    case resources = "calendar-resources"
}

public enum DelegateAccess: String, Codable, Sendable, Hashable {
    case read, write
}

public struct CalendarDelegates: Sendable, Hashable {
    public var readers: [URL]
    public var writers: [URL]

    public init(readers: [URL], writers: [URL]) {
        self.readers = readers
        self.writers = writers
    }
}

/// Someone whose calendars the login may act on.
public struct CalendarDelegator: Sendable, Hashable {
    public var principal: URL
    public var access: DelegateAccess

    public init(principal: URL, access: DelegateAccess) {
        self.principal = principal
        self.access = access
    }
}

/// One attendee's part of a free/busy answer.
public struct FreeBusyAnswer: Sendable, Hashable {
    /// The email address asked about, without `mailto:`.
    public var address: String
    /// RFC 5546 request status: `2.0;Success`, `3.7;Could not find principal`.
    public var status: String
    /// A `VFREEBUSY` reply in a `VCALENDAR`, when the server knows the person.
    public var calendarData: String?

    public init(address: String, status: String, calendarData: String?) {
        self.address = address
        self.status = status
        self.calendarData = calendarData
    }

    /// Whether the answer says anything. When it does not, the attendee is unknown: showing
    /// them as free would be a guess.
    public var isKnown: Bool { status.hasPrefix("2.") && calendarData != nil }
}

public enum CalendarAddress {
    /// The email address in a calendar user address, or nil for one that is not `mailto:`.
    public static func email(fromMailto address: String) -> String? {
        guard address.lowercased().hasPrefix("mailto:") else { return nil }
        return String(address.dropFirst("mailto:".count))
    }
}
