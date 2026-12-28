// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import GRDB

/// A row of `calendar`: one CalDAV collection a login can see, its own, shared to it, or in
/// the home of someone who delegated to it.
///
/// Every column is the server's except ``syncToken`` and ``lastSyncAt``, which are the
/// mirror's bookkeeping and which ``MailStore/syncCalendars(_:loginId:delegatorURL:)`` keeps.
public struct CalendarRecord: Codable, FetchableRecord, MutablePersistableRecord, Sendable, Equatable {
    public static let databaseTableName = "calendar"

    public var id: Int64?
    public var loginId: Int64
    public var url: String
    public var displayName: String?
    public var color: String?
    public var isWritable: Bool
    public var supportsEvents: Bool
    public var supportsTasks: Bool
    /// The login's default scheduling calendar. At most one per login, by convention only.
    public var isDefaultSchedule: Bool
    /// The server's `calendar-order`, or the place in the listing when it has none.
    public var position: Int
    public var fetchedAt: Int64
    /// The RFC 6578 token to resume from. Nil means the objects were never synced.
    public var syncToken: String?
    public var lastSyncAt: Int64?
    /// `oc:calendar-enabled`: whether the user shows the calendar, on the web as well as here.
    /// Its objects are mirrored either way, so showing it is instant (ADR-0142).
    public var isEnabled: Bool
    /// `oc:owner-principal` when it is not the login's own, as on `addressBook`.
    public var sharedBy: String?
    public var ownerName: String?
    /// The principal whose home the calendar was listed in, when that is someone who delegated
    /// to this login. Not always the owner: a delegator also sees calendars shared to them.
    public var delegatorURL: String?
    public var canShare: Bool
    public var canPublish: Bool
    /// `oc:invite` as JSON, for the sharing sheet. The store does not look inside.
    public var sharesJSON: String
    /// The public link. Nil means not published.
    public var publishURL: String?
    /// Where a subscription's events come from. Nil for an ordinary calendar.
    public var sourceURL: String?
    /// `schedule-calendar-transp`: events here never make the user busy.
    public var isTransparent: Bool
    /// The default reminder for a new event with a time, in seconds from its start. Nil: none.
    public var defaultAlarmPartDay: Int?
    /// The same for a new all-day event.
    public var defaultAlarmFullDay: Int?
    /// `disable-alarm-notifications`: no reminder of this calendar is shown.
    public var isMuted: Bool
    /// Deleted here, and the server has not been told yet. No query returns such a calendar or
    /// what is in it; its rows stay so that **Discard** can bring them back (ADR-0197). Only the
    /// queue changes it, and a list merge keeps it.
    public internal(set) var isRemoved = false

    public init(
        id: Int64? = nil,
        loginId: Int64,
        url: String,
        displayName: String? = nil,
        color: String? = nil,
        isWritable: Bool = true,
        supportsEvents: Bool = true,
        supportsTasks: Bool = false,
        isDefaultSchedule: Bool = false,
        position: Int = 0,
        fetchedAt: Int64,
        syncToken: String? = nil,
        lastSyncAt: Int64? = nil,
        isEnabled: Bool = true,
        sharedBy: String? = nil,
        ownerName: String? = nil,
        delegatorURL: String? = nil,
        canShare: Bool = false,
        canPublish: Bool = false,
        sharesJSON: String = "[]",
        publishURL: String? = nil,
        sourceURL: String? = nil,
        isTransparent: Bool = false,
        defaultAlarmPartDay: Int? = nil,
        defaultAlarmFullDay: Int? = nil,
        isMuted: Bool = false
    ) {
        self.id = id
        self.loginId = loginId
        self.url = url
        self.displayName = displayName
        self.color = color
        self.isWritable = isWritable
        self.supportsEvents = supportsEvents
        self.supportsTasks = supportsTasks
        self.isDefaultSchedule = isDefaultSchedule
        self.position = position
        self.fetchedAt = fetchedAt
        self.syncToken = syncToken
        self.lastSyncAt = lastSyncAt
        self.isEnabled = isEnabled
        self.sharedBy = sharedBy
        self.ownerName = ownerName
        self.delegatorURL = delegatorURL
        self.canShare = canShare
        self.canPublish = canPublish
        self.sharesJSON = sharesJSON
        self.publishURL = publishURL
        self.sourceURL = sourceURL
        self.isTransparent = isTransparent
        self.defaultAlarmPartDay = defaultAlarmPartDay
        self.defaultAlarmFullDay = defaultAlarmFullDay
        self.isMuted = isMuted
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// A row of `calendarObject`: one resource of a calendar, which is one event or task with
/// every override of its series.
///
/// ``ics`` is the authority and the other columns are extracted from it when it is written
/// (ADR-0142). Occurrences are not here: the recurrence engine computes them from ``ics``.
public struct CalendarObjectRecord: Codable, FetchableRecord, Sendable, Equatable, Identifiable {
    /// Local, never reused, and kept while the resource stays at its href.
    public var id: Int64
    public var calendarId: Int64
    public var href: String
    /// Nil for a local object the server has not answered for yet.
    public var etag: String?
    public var uid: String?
    /// `VEVENT`, `VTODO` or `VJOURNAL`.
    public var component: String
    /// Goes up by one whenever ``ics`` changes, and only then. With ``id`` it is the key an
    /// expansion can be cached under; the ETag is not, because a local edit has none (ADR-0182).
    public var version: Int
    public var summary: String?
    public var status: String?
    /// The start of the earliest occurrence, unix seconds. Nil for a task without a date.
    public var firstStart: Int64?
    /// The end of the last occurrence, unix seconds. Nil, with a ``firstStart``, for a series
    /// that never ends.
    public var lastEnd: Int64?
    public var isAllDay: Bool
    /// The user's own answer (`PARTSTAT`), when they are an attendee.
    public var ownPartstat: String?
    public var ics: String
}

/// A calendar object as sync or an edit has it, ready to be written.
///
/// No `id` and no `version`: the row is found by `(calendarId, href)` and the store counts the
/// versions. ``location`` and ``description`` go to the search index only.
public struct CalendarObjectWrite: Sendable, Equatable {
    public var href: String
    public var etag: String?
    public var uid: String?
    public var component: String
    public var ics: String
    public var summary: String?
    public var status: String?
    public var firstStart: Int64?
    public var lastEnd: Int64?
    public var isAllDay: Bool
    public var ownPartstat: String?
    public var location: String?
    public var description: String?
    public var attendees: [CalendarAttendeeWrite]

    /// - Parameters:
    ///   - firstStart: the start of the earliest occurrence, unix seconds; nil when undated.
    ///   - lastEnd: the end of the last occurrence. **Nil means the series never ends**, so an
    ///     object with one occurrence must pass its end, or it is a candidate for every range.
    public init(
        href: String,
        etag: String? = nil,
        uid: String?,
        component: String,
        ics: String,
        summary: String? = nil,
        status: String? = nil,
        firstStart: Int64?,
        lastEnd: Int64?,
        isAllDay: Bool = false,
        ownPartstat: String? = nil,
        location: String? = nil,
        description: String? = nil,
        attendees: [CalendarAttendeeWrite] = []
    ) {
        self.href = href
        self.etag = etag
        self.uid = uid
        self.component = component
        self.ics = ics
        self.summary = summary
        self.status = status
        self.firstStart = firstStart
        self.lastEnd = lastEnd
        self.isAllDay = isAllDay
        self.ownPartstat = ownPartstat
        self.location = location
        self.description = description
        self.attendees = attendees
    }
}

/// One person on an object being written: an attendee, or the organiser.
public struct CalendarAttendeeWrite: Sendable, Equatable {
    /// The address without `mailto:`.
    public var email: String
    public var name: String?
    public var partstat: String?
    public var isOrganizer: Bool

    public init(email: String, name: String? = nil, partstat: String? = nil, isOrganizer: Bool = false) {
        self.email = email
        self.name = name
        self.partstat = partstat
        self.isOrganizer = isOrganizer
    }
}

/// A row of `calendarAttendee`.
public struct CalendarAttendeeRecord: Codable, FetchableRecord, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var objectId: Int64
    public var position: Int
    public var email: String
    public var name: String?
    public var partstat: String?
    public var isOrganizer: Bool
}

/// One mirrored message about an event, with the iMIP objects it carries.
public struct InvitationMessageRecord: Decodable, FetchableRecord, Sendable, Equatable, Identifiable {
    /// Local `message.id`.
    public var id: Int64
    /// The `Message-ID` header: two copies of one message share it.
    public var messageId: String?
    public var mailboxId: Int64
    public var subject: String?
    public var fromEmail: String?
    public var fromLabel: String?
    public var sentAt: Int64
    /// The server's `scheduling` array. Nil once the local copy of the body was removed.
    public var schedulingJSON: String?
}

/// A row of `serverSnapshot`: what one login's server was, and had, when it was last asked
/// (ADR-0151).
///
/// Apps and features are plain strings here. Which feature needs which version or app is a
/// pure function of this row, and lives with the feature table rather than in the store.
public struct ServerSnapshotRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable {
    public static let databaseTableName = "serverSnapshot"

    public var loginId: Int64
    /// `36.0.0`, as `version.major`, `.minor` and `.micro` of the capabilities answer spell it.
    public var serverVersion: String
    /// The ids of the apps enabled for this user.
    public var apps: [String]
    /// The capabilities object as the server sent it.
    public var capabilitiesJSON: String
    /// Features a route has answered 404, 405 or 501 for since ``checkedAt``. The next check
    /// replaces the row, which clears them.
    public var refusedFeatures: [String]
    public var checkedAt: Int64

    /// The two lists are JSON text in the table, and the columns say so like every other one.
    enum CodingKeys: String, CodingKey {
        case loginId, serverVersion, capabilitiesJSON, checkedAt
        case apps = "appsJSON"
        case refusedFeatures = "refusedFeaturesJSON"
    }

    public init(
        loginId: Int64,
        serverVersion: String,
        apps: [String],
        capabilitiesJSON: String = "{}",
        refusedFeatures: [String] = [],
        checkedAt: Int64
    ) {
        self.loginId = loginId
        self.serverVersion = serverVersion
        self.apps = apps
        self.capabilitiesJSON = capabilitiesJSON
        self.refusedFeatures = refusedFeatures
        self.checkedAt = checkedAt
    }
}
