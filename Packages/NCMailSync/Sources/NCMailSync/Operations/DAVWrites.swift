// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
public import NCMailNet
public import NCMailStore

/// A queued CardDAV/CalDAV write: what to send, and what it overwrote.
///
/// One shape for every DAV kind. Which fields matter is the kind's business:
///
/// | Kind | Uses |
/// | --- | --- |
/// | `contactPut` | `href`, `body` (the full vCard), `etag` (nil creates), `editedProperties` |
/// | `contactDelete` | `href`, `etag`, `transfer` when it is half of a move to another login, `mergedInto` |
/// | `contactMove` | `contactId`, `href` (where it was), `etag`, `destinationHref`, `destinationAddressBookId` |
/// | `addressBookCreate` | `href` (the new collection), `displayName`, `color` |
/// | `addressBookUpdate` | `href`, `displayName`, `color` |
/// | `addressBookDelete` | `href`, `before.addressBook`; also how somebody leaves a book shared with them |
/// | `addressBookShare` | `href`, `sharee`, `shareReadOnly`, `displayName` (the sharee's), `before.share` |
/// | `addressBookUnshare` | `href`, `sharee`, `before.share` |
/// | `calendarCreate`, `calendarUpdate`, `calendarDelete`, `calendarMove`, `calendarSplit` | `href`, \
/// `body`, `etag`, `destinationHref`, `created`: one change of one object |
/// | `calendarAnswer` | the same, and `attendee`, `joining`, `scheduleReply` |
/// | `calendarCollection…`, `calendarSubscribe` | `href` (the calendar), `calendarChange`, `components`, \
/// `sourceURL` |
/// | `calendarDefault` | `calendarId`, `before.calendar` (the one it was) |
/// | `calendarBirthdays` | `calendarId`, `href` (the birthday calendar) |
/// | `contactFavorite` | `contactId`, `href`, `enabled` (the new favourite state), `before.isFavorite` |
/// | `contactSocialAvatar` | `href`, `collectionHref`, `contactUID`, `socialNetwork` |
/// | `contactSocialSetting` | `enabled`, `before.isEnabled`; not DAV, and sent by the same handler |
///
/// Every `href` is the server's host-relative path, as a multistatus spells it.
public struct DAVWritePayload: Codable, Sendable, Equatable {
    public var loginId: Int64
    public var addressBookId: Int64?
    public var calendarId: Int64?
    public var contactId: Int64?
    /// The address book or calendar collection the object lives in.
    public var collectionHref: String?
    public var href: String?
    public var body: String?
    /// `If-Match`. Nil on a put means create, sent with no precondition.
    public var etag: String?
    /// vCard property names the user changed, which is what a 412 reapplies onto the
    /// server's newer copy (ADR-0069).
    public var editedProperties: [String]
    public var displayName: String?
    public var color: String?
    /// `principal:principals/users/<id>` or a group principal.
    public var sharee: String?
    public var shareReadOnly: Bool?
    /// The address book's on/off toggle, stored server-side as `oc:enabled` ("1"/"0";
    /// absent means enabled — measured by WS-24 against web Contacts).
    public var enabled: Bool?
    /// The `X-SOCIALPROFILE` type a `contactSocialAvatar` asks the server to fetch from
    /// (`gravatar`, `mastodon`, …), lowercased as the Contacts app's route wants it.
    public var socialNetwork: String?
    /// The card's vCard `UID`, which the Contacts app's social route names a card by.
    public var contactUID: String?
    /// Where a `calendarMove` or `contactMove` puts the object. `href` stays where it was, which
    /// is what the server still knows it by.
    public var destinationHref: String?
    public var destinationCalendarId: Int64?
    public internal(set) var destinationAddressBookId: Int64?
    /// Other places an earlier attempt or an earlier move may have left the card in.
    var via: [String]?
    /// New objects that belong to this change and are sent before it: the second half of
    /// "this and future".
    public var created: [CalendarNewObject]?
    /// What a `calendarCollection…` or `calendarSubscribe` sets.
    public internal(set) var calendarChange: CalendarChange?
    /// `VEVENT` and `VTODO`, which only the creation of a calendar decides.
    public internal(set) var components: [String]?
    /// The feed of a `calendarSubscribe`.
    public internal(set) var sourceURL: String?
    /// The address an invitation was answered for.
    public internal(set) var attendee: String?
    /// Set while the row waits for the user's decision.
    var conflict: CalendarStop?
    var transfer: CalendarTransfer?
    /// On a deletion: the row of the contact this one was merged into. It waits until that one is saved,
    /// because until then this card is the only one that has what came from it (ADR-0276).
    var mergedInto: Int64?
    /// Which requests of this write went out. Nil until the first one.
    var progress: CalendarProgress?
    /// Undoes on the server what a discarded write had done there. The mirror is as it should be
    /// already, so discarding this one changes nothing here.
    var isCleanup: Bool?
    /// On a deletion that takes an earlier change back: somebody else's edit of the object stops it.
    /// The user asked for the change to go away, and not for that.
    var isOnlyIfUnchanged: Bool?
    /// A guest joining a forwarded invitation must be added to the server's copy too.
    var joining: Bool?
    /// `false` puts a calendar object with `Schedule-Reply: F`, so the server stores the
    /// user's invitation answer without mailing the organiser. Nil — every row queued before
    /// the field existed, and every write that is not an answer — leaves scheduling alone.
    public var scheduleReply: Bool?
    public var before: DAVWriteSnapshot

    public init(
        loginId: Int64,
        addressBookId: Int64? = nil,
        calendarId: Int64? = nil,
        contactId: Int64? = nil,
        collectionHref: String? = nil,
        href: String? = nil,
        body: String? = nil,
        etag: String? = nil,
        editedProperties: [String] = [],
        displayName: String? = nil,
        color: String? = nil,
        sharee: String? = nil,
        shareReadOnly: Bool? = nil,
        enabled: Bool? = nil,
        socialNetwork: String? = nil,
        contactUID: String? = nil,
        destinationHref: String? = nil,
        destinationCalendarId: Int64? = nil,
        created: [CalendarNewObject]? = nil,
        scheduleReply: Bool? = nil,
        before: DAVWriteSnapshot = DAVWriteSnapshot()
    ) {
        self.loginId = loginId
        self.addressBookId = addressBookId
        self.calendarId = calendarId
        self.contactId = contactId
        self.collectionHref = collectionHref
        self.href = href
        self.body = body
        self.etag = etag
        self.editedProperties = editedProperties
        self.displayName = displayName
        self.color = color
        self.sharee = sharee
        self.shareReadOnly = shareReadOnly
        self.enabled = enabled
        self.socialNetwork = socialNetwork
        self.contactUID = contactUID
        self.destinationHref = destinationHref
        self.destinationCalendarId = destinationCalendarId
        self.created = created
        self.scheduleReply = scheduleReply
        self.before = before
    }

    /// `later` folded into this one: later content and etag, both sets of edited
    /// properties, this one's `before` — reverting the fold reaches the state before the
    /// first edit.
    func merging(_ later: DAVWritePayload) -> DAVWritePayload {
        var merged = later
        merged.editedProperties = editedProperties + later.editedProperties.filter { !editedProperties.contains($0) }
        merged.before = before
        // The first write's precondition is the one the server can check: the later write's
        // etag, if it had one, was read from the same unchanged server copy.
        merged.etag = etag ?? later.etag
        // Collection updates carry only the fields they change (a rename has no `enabled`, a
        // toggle no `displayName`): a field the later write leaves out is still this one's,
        // or a rename followed by a toggle would PROPPATCH the toggle alone (WS-36, measured).
        merged.displayName = later.displayName ?? displayName
        merged.enabled = later.enabled ?? enabled
        merged.color = later.color ?? color
        // An edit of a card on its way from another login is still that card.
        merged.transfer = transfer ?? later.transfer
        return merged
    }
}

extension DAVWritePayload {
    /// Every path this row touches on the server.
    var hrefs: Set<String> {
        Set([href, destinationHref].compactMap(\.self) + (created ?? []).map(\.href) + (via ?? []))
    }
}

/// An object a queued change creates beside the one it edits.
public struct CalendarNewObject: Codable, Sendable, Equatable {
    public var calendarId: Int64
    public var href: String
    public var body: String

    public init(calendarId: Int64, href: String, body: String) {
        self.calendarId = calendarId
        self.href = href
        self.body = body
    }
}

/// What a DAV write overwrote, for **Discard**.
public struct DAVWriteSnapshot: Codable, Sendable, Equatable {
    /// False for a create.
    public var existed: Bool
    public var body: String?
    public var etag: String?
    public var displayName: String?
    public var color: String?
    /// The card's favourite flag before a `contactFavorite`, so Discard of two folded toggles
    /// goes back to where the user started rather than inverting the last one.
    public var isFavorite: Bool?
    /// The calendar before a change of its own.
    public internal(set) var calendar: CalendarRecord?
    /// The address book before it was deleted or left.
    public internal(set) var addressBook: AddressBookRecord?
    /// The share before it was changed or taken back. Nil when there was none.
    public internal(set) var share: AddressBookShareRecord?
    /// The switch before a `contactSocialSetting`.
    public internal(set) var isEnabled: Bool?

    public init(
        existed: Bool = true,
        body: String? = nil,
        etag: String? = nil,
        displayName: String? = nil,
        color: String? = nil,
        isFavorite: Bool? = nil
    ) {
        self.existed = existed
        self.body = body
        self.etag = etag
        self.displayName = displayName
        self.color = color
        self.isFavorite = isFavorite
    }
}

/// One DAV row, as the handler sees it.
public struct DAVWrite: Sendable, Equatable {
    /// The oldest `pendingOperation.id` of the (collapsed) write.
    public var operationId: Int64
    public var kind: OperationKind
    public var payload: DAVWritePayload
    /// The drainer parked this row after the handler gave up on a 412: it waits for the
    /// user's **Retry now** or **Discard**, and a sync must not overwrite its href.
    public var isConflicted: Bool
    /// Every path the write covers, host-relative and percent-encoded as a multistatus spells
    /// it: the object, where a move takes it, the second object of a split, a calendar (with
    /// its trailing slash), and whatever the rows folded into it covered. A sync leaves all of
    /// them alone until the write is gone from the queue.
    public var hrefs: Set<String>

    public init(
        operationId: Int64,
        kind: OperationKind,
        payload: DAVWritePayload,
        isConflicted: Bool = false,
        hrefs: Set<String>? = nil
    ) {
        self.operationId = operationId
        self.kind = kind
        self.payload = payload
        self.isConflicted = isConflicted
        self.hrefs = hrefs ?? payload.hrefs
    }

    /// The write a queue row holds, or nil for a row of any other kind.
    public init?(record: PendingOperationRecord) {
        guard
            let id = record.id,
            let kind = OperationKind(rawValue: record.kind), kind.isDAV,
            let payload = OperationPayload.decode(record.payloadJSON).dav
        else { return nil }
        self.init(
            operationId: id,
            kind: kind,
            payload: payload,
            isConflicted: record.lastError.map(DAVWrite.parkedMarkers.contains) ?? false
        )
    }

    /// A folded write. Nil for a mail operation.
    init?(_ item: CollapsedOperation) {
        guard item.kind.isDAV, let payload = item.payload.dav else { return nil }
        self.init(
            operationId: item.id, kind: item.kind, payload: payload, isConflicted: item.isParked, hrefs: item.hrefs)
    }

    /// `pendingOperation.lastError` of a parked conflict.
    public static let conflictMarker = "conflict"

    /// What `lastError` says of a row that waits for the user and is not retried by itself.
    static let parkedMarkers = Set(ContactProblem.Reason.allCases.map(\.rawValue) + [CalendarStop.refusedMarker])
}

/// Who applies, sends and reverts the contact kinds: the contacts sync (WS-24). The calendar
/// kinds change the mirror in the queue's own transaction and are sent by
/// ``CalendarWriteSender``.
///
/// The queue owns ordering, persistence, backoff and the popover; the handler owns the vCard
/// mapping onto the mirror's contact rows and the 412 recovery. Errors from
/// ``send(_:)`` may be `DAVError` or `MailError`; the drainer maps both.
public protocol DAVWriteHandling: Sendable {
    /// The optimistic local change, called right after the row is queued.
    func apply(_ write: DAVWrite) async throws
    /// The request, called by the drainer in queue order.
    func send(_ write: DAVWrite) async throws
    /// **Discard**: put ``DAVWritePayload/before`` back.
    func revert(_ write: DAVWrite) async
}

/// The plain `DAVClient` verbs for each contact kind, with no recovery of its own.
///
/// A handler's ``DAVWriteHandling/send(_:)`` delegates here and wraps the 412 case.
public struct DAVWriteSender: Sendable {
    private let client: DAVClient

    public init(client: DAVClient) {
        self.client = client
    }

    /// The new ETag of a put when the server sent one; nil otherwise.
    @discardableResult
    public func send(_ write: DAVWrite) async throws -> String? {
        let payload = write.payload
        guard let href = payload.href else { throw DAVError.notFound }
        let url = client.resolve(href: href)
        switch write.kind {
        case .contactPut:
            return try await client.put(
                url,
                data: Data((payload.body ?? "").utf8),
                contentType: "text/vcard; charset=utf-8",
                ifMatch: payload.etag
            )
        case .contactDelete, .addressBookDelete:
            try await client.delete(url, ifMatch: payload.etag)
        case .addressBookCreate:
            try await client.mkcolExtended(
                url,
                resourceTypes: [DAVWriteSender.addressbook],
                properties: properties(of: payload)
            )
        case .addressBookUpdate:
            try await client.proppatch(url, set: properties(of: payload))
        case .addressBookShare:
            guard let sharee = payload.sharee else { throw DAVError.notFound }
            try await client.share(url, with: sharee, readOnly: payload.shareReadOnly ?? false)
        case .addressBookUnshare:
            guard let sharee = payload.sharee else { throw DAVError.notFound }
            try await client.unshare(url, from: sharee)
        default:
            throw DAVError.invalidResponse("not a DAV kind")
        }
        return nil
    }

    private func properties(of payload: DAVWritePayload) -> [DAVProposedProperty] {
        var properties: [DAVProposedProperty] = []
        if let name = payload.displayName {
            properties.append(DAVProposedProperty(DAVWriteSender.displayName, name))
        }
        if let enabled = payload.enabled {
            properties.append(DAVProposedProperty(DAVWriteSender.ocEnabled, enabled ? "1" : "0"))
        }
        if let color = payload.color {
            properties.append(DAVProposedProperty(DAVWriteSender.addressBookColor, color))
        }
        return properties
    }

    static let addressbook = DAVQualifiedName.addressbook
    static let displayName = DAVQualifiedName.displayname
    static let ocEnabled = DAVQualifiedName(DAVQualifiedName.owncloud, "enabled")
    /// Nextcloud's address book colour, in the Apple iCal namespace like the calendar one.
    static let addressBookColor = DAVQualifiedName("http://apple.com/ns/ical/", "calendar-color")
}
