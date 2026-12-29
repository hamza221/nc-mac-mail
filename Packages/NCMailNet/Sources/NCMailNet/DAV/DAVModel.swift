// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

/// An XML name with its namespace. DAV property names collide without one:
/// `displayname` is `DAV:`, `getctag` is calendarserver.org's.
public struct DAVQualifiedName: Sendable, Hashable, CustomStringConvertible {
    public var namespace: String
    public var name: String

    public init(_ namespace: String, _ name: String) {
        self.namespace = namespace
        self.name = name
    }

    public var description: String { "{\(namespace)}\(name)" }

    // The namespaces this client speaks.
    public static let dav = "DAV:"
    public static let carddav = "urn:ietf:params:xml:ns:carddav"
    public static let caldav = "urn:ietf:params:xml:ns:caldav"
    public static let calendarserver = "http://calendarserver.org/ns/"
    public static let owncloud = "http://owncloud.org/ns"
    public static let nextcloud = "http://nextcloud.org/ns"
    public static let sabre = "http://sabredav.org/ns"
    /// Where every calendar client keeps a calendar's colour and position.
    public static let apple = "http://apple.com/ns/ical/"
    /// Not ``nextcloud``: the web Contacts app's cdav-library names its own properties under
    /// `.com`, and sabre stores them as dead properties under exactly that URI (WS-35, measured).
    public static let nextcloudCom = "http://nextcloud.com/ns"

    // DAV:
    public static let resourcetype = DAVQualifiedName(dav, "resourcetype")
    public static let displayname = DAVQualifiedName(dav, "displayname")
    public static let getetag = DAVQualifiedName(dav, "getetag")
    public static let syncToken = DAVQualifiedName(dav, "sync-token")
    public static let currentUserPrincipal = DAVQualifiedName(dav, "current-user-principal")
    public static let collection = DAVQualifiedName(dav, "collection")
    public static let getcontenttype = DAVQualifiedName(dav, "getcontenttype")
    /// RFC 3744. Its `privilege` children each wrap one privilege element;
    /// ``DAVResource/privileges`` reads the wrapped names flat.
    public static let currentUserPrivilegeSet = DAVQualifiedName(dav, "current-user-privilege-set")

    // CardDAV / CalDAV / calendarserver
    public static let addressbook = DAVQualifiedName(carddav, "addressbook")
    public static let addressbookHomeSet = DAVQualifiedName(carddav, "addressbook-home-set")
    public static let addressData = DAVQualifiedName(carddav, "address-data")
    public static let calendar = DAVQualifiedName(caldav, "calendar")
    public static let calendarHomeSet = DAVQualifiedName(caldav, "calendar-home-set")
    public static let calendarData = DAVQualifiedName(caldav, "calendar-data")
    public static let supportedCalendarComponentSet = DAVQualifiedName(caldav, "supported-calendar-component-set")
    public static let getctag = DAVQualifiedName(calendarserver, "getctag")

    // A calendar's own properties
    public static let ownerPrincipal = DAVQualifiedName(owncloud, "owner-principal")
    public static let ownerDisplayName = DAVQualifiedName(nextcloudCom, "owner-displayname")
    public static let readOnly = DAVQualifiedName(owncloud, "read-only")
    public static let calendarColor = DAVQualifiedName(apple, "calendar-color")
    public static let calendarOrder = DAVQualifiedName(apple, "calendar-order")
    public static let calendarEnabled = DAVQualifiedName(owncloud, "calendar-enabled")
    public static let calendarTimeZone = DAVQualifiedName(caldav, "calendar-timezone")
    public static let scheduleTransparency = DAVQualifiedName(caldav, "schedule-calendar-transp")
    /// `oc:invite`: who the calendar or address book is shared with.
    public static let invite = DAVQualifiedName(owncloud, "invite")
    public static let allowedSharingModes = DAVQualifiedName(calendarserver, "allowed-sharing-modes")
    public static let publishURL = DAVQualifiedName(calendarserver, "publish-url")
    public static let subscribed = DAVQualifiedName(calendarserver, "subscribed")
    public static let subscriptionSource = DAVQualifiedName(calendarserver, "source")
    public static let refreshRate = DAVQualifiedName(apple, "refreshrate")
    public static let defaultAlarmPartDay = DAVQualifiedName(nextcloudCom, "default-alarm-part-day")
    public static let defaultAlarmFullDay = DAVQualifiedName(nextcloudCom, "default-alarm-full-day")
    public static let disableAlarmNotifications = DAVQualifiedName(nextcloudCom, "disable-alarm-notifications")

    // Trash bin
    public static let trashBin = DAVQualifiedName(nextcloudCom, "trash-bin")
    public static let deletedCalendar = DAVQualifiedName(nextcloudCom, "deleted-calendar")
    public static let trashBinRetention = DAVQualifiedName(nextcloudCom, "trash-bin-retention-duration")
    public static let deletedAt = DAVQualifiedName(nextcloudCom, "deleted-at")
    public static let trashedCalendarURI = DAVQualifiedName(nextcloudCom, "calendar-uri")
    public static let trashedSourceCalendarURI = DAVQualifiedName(nextcloudCom, "source-calendar-uri")
    public static let trashedOwnerPrincipal = DAVQualifiedName(nextcloudCom, "calendar-owner-principal-uri")
    public static let delegator = DAVQualifiedName(nextcloudCom, "delegator")

    // Principals and scheduling
    public static let principalURL = DAVQualifiedName(dav, "principal-URL")
    public static let groupMemberSet = DAVQualifiedName(dav, "group-member-set")
    public static let groupMembership = DAVQualifiedName(dav, "group-membership")
    public static let emailAddress = DAVQualifiedName(sabre, "email-address")
    public static let language = DAVQualifiedName(nextcloudCom, "language")
    public static let calendarUserType = DAVQualifiedName(caldav, "calendar-user-type")
    public static let calendarUserAddressSet = DAVQualifiedName(caldav, "calendar-user-address-set")
    public static let scheduleInbox = DAVQualifiedName(caldav, "schedule-inbox")
    public static let scheduleOutbox = DAVQualifiedName(caldav, "schedule-outbox")
    public static let scheduleInboxURL = DAVQualifiedName(caldav, "schedule-inbox-URL")
    public static let scheduleOutboxURL = DAVQualifiedName(caldav, "schedule-outbox-URL")
    public static let scheduleDefaultCalendarURL = DAVQualifiedName(caldav, "schedule-default-calendar-URL")
    /// `VAVAILABILITY` on the scheduling inbox: the working hours of the personal settings.
    public static let calendarAvailability = DAVQualifiedName(caldav, "calendar-availability")
    public static let roomType = DAVQualifiedName(nextcloudCom, "room-type")
    public static let roomSeatingCapacity = DAVQualifiedName(nextcloudCom, "room-seating-capacity")
    public static let roomBuildingName = DAVQualifiedName(nextcloudCom, "room-building-name")
    public static let roomBuildingAddress = DAVQualifiedName(nextcloudCom, "room-building-address")
    public static let roomBuildingStory = DAVQualifiedName(nextcloudCom, "room-building-story")
    public static let roomBuildingRoomNumber = DAVQualifiedName(nextcloudCom, "room-building-room-number")
    public static let roomFeatures = DAVQualifiedName(nextcloudCom, "room-features")

    /// Web Contacts' favourite marker: a dead property on the card resource, `"1"` when set
    /// and absent (404 propstat) otherwise. Not in the vCard; PROPPATCHing it moves neither
    /// the ETag nor the sync-token (ADR-0092).
    public static let favorite = DAVQualifiedName(nextcloudCom, "favorite")
}

/// One element found inside a DAV property, or written into one.
/// `resourcetype`'s children name the collection kinds; CalDAV's `comp`
/// carries its component in a `name` attribute; `oc:invite` nests three deep.
public struct DAVElement: Sendable, Equatable {
    public var name: DAVQualifiedName
    public var attributes: [String: String]
    /// The element's own characters, as sent.
    public var text: String
    public var children: [DAVElement]

    public init(
        _ name: DAVQualifiedName,
        attributes: [String: String] = [:],
        text: String = "",
        children: [DAVElement] = []
    ) {
        self.name = name
        self.attributes = attributes
        self.text = text
        self.children = children
    }

    public func child(_ name: DAVQualifiedName) -> DAVElement? {
        children.first { $0.name == name }
    }

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// A property value as the multistatus carried it.
public enum DAVPropertyValue: Sendable, Equatable {
    /// Text content: an etag, a display name, a whole vCard.
    case text(String)
    /// `DAV: href` children: a principal, a home set.
    case hrefs([String])
    /// Non-href child elements: resource types, supported components.
    case elements([DAVElement])
    /// Present but empty — a 404 propstat lists requested names this way.
    case empty

    public var text: String? {
        if case .text(let value) = self { return value }
        return nil
    }

    public var hrefs: [String] {
        if case .hrefs(let values) = self { return values }
        return []
    }

    public var elements: [DAVElement] {
        if case .elements(let values) = self { return values }
        return []
    }
}

/// One `propstat` group: the properties that share one status.
public struct DAVPropstat: Sendable, Equatable {
    public var status: Int
    public var properties: [DAVQualifiedName: DAVPropertyValue]
}

/// One `response` of a multistatus.
public struct DAVResource: Sendable, Equatable {
    /// As the server sent it: host-relative (`/remote.php/dav/…`).
    public var href: String
    /// The response-level status — only present on the "bare" shape, like a
    /// sync-collection's 404 for a removed resource or its 507 truncation mark.
    public var status: Int?
    public var propstats: [DAVPropstat]

    /// The properties that came back 200, merged.
    public var okProperties: [DAVQualifiedName: DAVPropertyValue] {
        var merged: [DAVQualifiedName: DAVPropertyValue] = [:]
        for propstat in propstats where propstat.status == 200 {
            merged.merge(propstat.properties) { first, _ in first }
        }
        return merged
    }

    public func property(_ name: DAVQualifiedName) -> DAVPropertyValue? {
        okProperties[name]
    }

    // MARK: - Common properties, typed

    /// The etag with its surrounding quotes kept: `If-Match` wants the exact
    /// server token, and stripping quotes loses weak-validator prefixes.
    public var etag: String? { property(.getetag)?.text }
    public var displayName: String? { property(.displayname)?.text }
    public var syncToken: String? { property(.syncToken)?.text }
    public var ctag: String? { property(.getctag)?.text }
    public var addressData: String? { property(.addressData)?.text }
    public var calendarData: String? { property(.calendarData)?.text }
    /// `nc:favorite`: true for `"1"`, false when the server answered it empty or 404 (how an
    /// unset dead property comes back), nil when the request did not ask for it.
    public var isFavorite: Bool? {
        if let value = property(.favorite) { return value.text == "1" }
        return propstats.contains { $0.properties[.favorite] != nil } ? false : nil
    }

    public var resourceTypes: [DAVQualifiedName] {
        property(.resourcetype)?.elements.map(\.name) ?? []
    }
    public var isCollection: Bool { resourceTypes.contains(.collection) }
    public var isAddressbook: Bool { resourceTypes.contains(.addressbook) }
    public var isCalendar: Bool { resourceTypes.contains(.calendar) }

    /// CalDAV's `supported-calendar-component-set`, as component names.
    public var supportedCalendarComponents: [String] {
        property(.supportedCalendarComponentSet)?.elements.compactMap { $0.attributes["name"] } ?? []
    }

    /// The current user's privileges on this resource (`write`, `write-content`,
    /// `read`…), from `current-user-privilege-set`. The only reliable writability
    /// signal: Nextcloud's birthday calendar is read-only yet answers no
    /// `oc:read-only` (measured).
    public var privileges: [DAVQualifiedName] {
        property(.currentUserPrivilegeSet)?.elements.flatMap { $0.children.map(\.name) } ?? []
    }

    /// The single href of an href-valued property: `current-user-principal`,
    /// the home sets.
    public func firstHref(_ name: DAVQualifiedName) -> String? {
        property(name)?.hrefs.first
    }
}

/// A parsed `207 Multi-Status` body.
public struct DAVMultistatus: Sendable, Equatable {
    public var responses: [DAVResource]
    /// RFC 6578: the token that resumes where this answer stopped.
    public var syncToken: String?
}

/// The `Depth` header, which DAV requires on PROPFIND and REPORT.
public enum DAVDepth: String, Sendable {
    case zero = "0"
    case one = "1"
    case infinity = "infinity"
}

/// A property to write: PROPPATCH sets and extended MKCOL bodies.
public struct DAVProposedProperty: Sendable, Equatable {
    public var name: DAVQualifiedName
    public var value: DAVPropertyValue

    public init(_ name: DAVQualifiedName, _ value: String) {
        self.init(name, value: .text(value))
    }

    /// For the properties whose value is not text: an href, a component set.
    public init(_ name: DAVQualifiedName, value: DAVPropertyValue) {
        self.name = name
        self.value = value
    }
}

/// What `syncCollection` answers, split the way the sync engine consumes it.
public struct DAVSyncChanges: Sendable, Equatable {
    /// Resources to fetch or refresh, each with its etag.
    public var changed: [DAVResource]
    /// Resources the server deleted, resolved to absolute URLs.
    public var removed: [URL]
    /// Send this next time.
    public var newToken: String
    /// RFC 6578 truncation: the server stopped early (Nextcloud marks it with
    /// a per-collection 507 inside the 207). The token is still valid — call
    /// again with it until this clears. ADR-0076.
    public var truncated: Bool
}

/// The two discovery results principal discovery is for.
public struct DAVHomeSets: Sendable, Equatable {
    public var addressbookHome: URL?
    public var calendarHome: URL?
}
