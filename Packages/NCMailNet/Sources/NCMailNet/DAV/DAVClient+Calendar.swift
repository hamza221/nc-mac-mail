// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailCore

// MARK: - The calendar home

extension DAVClient {
    /// Everything in one calendar home: the login's own, or the home of someone who made the
    /// login their delegate.
    ///
    /// Two requests, because neither listing is complete. With the webcal header a
    /// subscription is a calendar with a sync token but has lost its source address; without
    /// it the address is there and the sync token is not (measured, ADR-0176).
    public func calendarHome(_ home: URL) async throws -> CalendarHome {
        async let listing = homeListing(home, webcalCaching: "On", properties: Self.calendarProperties)
        async let subscriptions = homeListing(
            home, webcalCaching: "Off", properties: [.resourcetype, .subscriptionSource, .refreshRate])
        let (resources, plain) = try await (listing, subscriptions)
        let sources = Dictionary(
            plain.filter { $0.resourceTypes.contains(.subscribed) }.map { ($0.href, $0) },
            uniquingKeysWith: { first, _ in first })

        var result = CalendarHome(url: home)
        for resource in resources {
            let url = resolve(href: resource.href)
            let types = resource.resourceTypes
            if types.contains(.deletedCalendar) {
                result.deletedCalendars.append(calendar(resource, at: url, subscription: nil))
            } else if types.contains(.calendar) {
                result.calendars.append(calendar(resource, at: url, subscription: sources[resource.href]))
            } else if types.contains(.scheduleInbox) {
                result.scheduleInbox = url
            } else if types.contains(.scheduleOutbox) {
                result.scheduleOutbox = url
            } else if types.contains(.trashBin) {
                let retention = resource.value(.trashBinRetention).flatMap(Int.init)
                result.trashBin = CalendarTrashBin(url: url, retention: retention.map { .seconds($0) })
            }
        }
        return result
    }

    /// One calendar as the server has it now. What a share or a publication left behind, because
    /// the server skips a share it does not allow and still answers 200 (measured).
    ///
    /// Never tells a subscription apart: that takes the two listings of ``calendarHome(_:)``.
    public func calendar(at url: URL) async throws -> RemoteCalendar {
        let resources = try await propfind(url, depth: .zero, properties: Self.calendarProperties)
        guard let resource = resources.first else { throw DAVError.invalidResponse("no calendar in the answer") }
        var calendar = calendar(resource, at: resolve(href: resource.href), subscription: nil)
        // Asked for by itself a calendar does not say whose it is (measured), and once published it lists
        // its owner among the shares. The home it is in is theirs.
        if calendar.ownerPrincipal == nil, let user = url.pathComponents.dropLast().last {
            calendar.shares?.removeAll { $0.principal == "principal:principals/users/" + user }
        }
        return calendar
    }

    private func homeListing(
        _ home: URL,
        webcalCaching: String,
        properties: [DAVQualifiedName]
    ) async throws -> [DAVResource] {
        let (data, _) = try await send(
            method: "PROPFIND",
            url: home,
            depth: .one,
            headers: [Self.webcalCachingHeader: webcalCaching],
            body: DAVRequestBody.propfind(properties)
        )
        return try DAVMultistatusParser.parse(data).responses
    }

    private static let calendarProperties: [DAVQualifiedName] = [
        .resourcetype, .displayname, .syncToken, .currentUserPrivilegeSet,
        .supportedCalendarComponentSet, .scheduleTransparency, .calendarTimeZone,
        .calendarColor, .calendarOrder, .calendarEnabled,
        .readOnly, .ownerPrincipal, .ownerDisplayName, .invite, .allowedSharingModes, .publishURL,
        .defaultAlarmPartDay, .defaultAlarmFullDay, .disableAlarmNotifications,
        .trashBinRetention, .deletedAt,
    ]

    private func calendar(_ resource: DAVResource, at url: URL, subscription: DAVResource?) -> RemoteCalendar {
        let ownerPrincipal = resource.value(.ownerPrincipal)
        let privileges = resource.privileges
        let isReadOnlyShare = resource.flag(.readOnly) ?? false
        var calendar = RemoteCalendar(url: url)
        calendar.displayName = resource.value(.displayname)
        calendar.syncToken = resource.value(.syncToken)
        calendar.ownerPrincipal = ownerPrincipal
        calendar.ownerDisplayName = resource.value(.ownerDisplayName)
        if !privileges.isEmpty {
            calendar.canWrite =
                !isReadOnlyShare && privileges.contains { $0.isDAV(anyOf: "write-content", "write", "all") }
        }
        // RFC 4791 §5.2.3: no component set means every component.
        calendar.components = resource.property(.supportedCalendarComponentSet).map { _ in
            Set(resource.supportedCalendarComponents.map { $0.uppercased() })
        }
        calendar.color = resource.value(.calendarColor)
        calendar.order = resource.value(.calendarOrder).flatMap(Int.init)
        calendar.isEnabled = resource.flag(.calendarEnabled)
        calendar.timeZone = resource.property(.calendarTimeZone)?.text
        calendar.isTransparent = resource.property(.scheduleTransparency).map {
            $0.elements.contains { $0.name == DAVQualifiedName(DAVQualifiedName.caldav, "transparent") }
        }
        calendar.shares = resource.property(.invite).map { invite in
            invite.elements.compactMap(Self.share).filter { share in
                // Publishing lists the owner as someone with write access (measured).
                ownerPrincipal.map { share.principal != "principal:" + $0 } ?? true
            }
        }
        let modes = resource.property(.allowedSharingModes)?.elements.map(\.name.name)
        calendar.canBeShared = modes?.contains("can-be-shared")
        calendar.canBePublished = modes?.contains("can-be-published")
        calendar.publishURL = resource.firstHref(.publishURL).flatMap { URL(string: $0) }
        calendar.defaultAlarmPartDay = resource.value(.defaultAlarmPartDay).flatMap(Int.init)
        calendar.defaultAlarmFullDay = resource.value(.defaultAlarmFullDay).flatMap(Int.init)
        calendar.isMuted = resource.flag(.disableAlarmNotifications)
        calendar.deletedAt = resource.date(.deletedAt)
        calendar.isSubscription = subscription != nil
        calendar.source = subscription?.firstHref(.subscriptionSource).flatMap { URL(string: $0) }
        calendar.refreshRate = subscription?.value(.refreshRate)
        return calendar
    }

    private static func share(_ user: DAVElement) -> CalendarShare? {
        guard let principal = user.child(DAVQualifiedName(DAVQualifiedName.dav, "href"))?.trimmedText else {
            return nil
        }
        let access = user.child(DAVQualifiedName(DAVQualifiedName.owncloud, "access"))
        let name = user.child(DAVQualifiedName(DAVQualifiedName.owncloud, "common-name"))?.trimmedText
        return CalendarShare(
            principal: principal,
            displayName: name,
            canWrite: access?.child(DAVQualifiedName(DAVQualifiedName.owncloud, "read-write")) != nil
        )
    }
}

// MARK: - Collections

extension DAVClient {
    /// `components` decides at creation, and only then, whether the calendar takes tasks.
    /// Ten calendars or subscriptions an hour; the eleventh answers 429 as
    /// ``DAVError/server(status:exception:message:)``.
    public func createCalendar(
        _ url: URL,
        name: String,
        color: String?,
        components: [String],
        order: Int? = nil,
        timeZone: String? = nil
    ) async throws {
        var properties: [DAVProposedProperty] = [
            .init(.displayname, name), .calendarEnabled(true),
            .init(
                .supportedCalendarComponentSet,
                value: .elements(
                    components.map {
                        DAVElement(DAVQualifiedName(DAVQualifiedName.caldav, "comp"), attributes: ["name": $0])
                    })),
        ]
        if let color { properties.append(.init(.calendarColor, color)) }
        if let order { properties.append(.init(.calendarOrder, String(order))) }
        if let timeZone { properties.append(.init(.calendarTimeZone, timeZone)) }
        try await mkcolExtended(url, resourceTypes: [.calendar], properties: properties)
    }

    /// The server fetches `source` from then on; the objects arrive by `sync-collection`.
    /// Whether it is switched on is not set here, because the server drops it when creating a
    /// subscription (measured): PROPPATCH it afterwards.
    public func subscribe(_ url: URL, name: String, color: String?, source: URL, order: Int? = nil) async throws {
        var properties: [DAVProposedProperty] = [
            .init(.displayname, name),
            .init(.subscriptionSource, value: .hrefs([source.absoluteString])),
        ]
        if let color { properties.append(.init(.calendarColor, color)) }
        if let order { properties.append(.init(.calendarOrder, String(order))) }
        try await mkcolExtended(url, resourceTypes: [.subscribed], properties: properties)
    }

    /// The owner takes a share back. A sharee who no longer wants the calendar deletes it
    /// from their own home instead.
    public func unshare(_ url: URL, from principal: String) async throws {
        try await post(url, DAVRequestBody.unshare(principal: principal))
    }

    /// Publishes the calendar and returns its public DAV address. The last path component is
    /// the token of the web page (`/apps/calendar/p/{token}`). Publishing again makes a new
    /// address next to the old one, so ask for ``RemoteCalendar/publishURL`` first.
    public func publish(_ url: URL) async throws -> URL {
        try await post(
            url, DAVRequestBody.command(DAVQualifiedName(DAVQualifiedName.calendarserver, "publish-calendar")))
        let resources = try await propfind(url, depth: .zero, properties: [.publishURL])
        guard let href = resources.first?.firstHref(.publishURL), let published = URL(string: href) else {
            throw DAVError.invalidResponse("published calendar without a publish-url")
        }
        return published
    }

    public func unpublish(_ url: URL) async throws {
        try await post(
            url, DAVRequestBody.command(DAVQualifiedName(DAVQualifiedName.calendarserver, "unpublish-calendar")))
    }

    /// Switches the login's birthday calendar on. Deleting the calendar switches it off.
    public func enableBirthdayCalendar(in home: URL) async throws {
        try await post(
            home,
            DAVRequestBody.command(DAVQualifiedName(DAVQualifiedName.nextcloudCom, "enable-birthday-calendar")))
    }

    private func post(_ url: URL, _ body: Data) async throws {
        _ = try await send(method: "POST", url: url, body: body)
    }
}

/// The calendar properties whose spelling on the wire is not obvious.
extension DAVProposedProperty {
    public static func calendarEnabled(_ enabled: Bool) -> DAVProposedProperty {
        .init(.calendarEnabled, enabled ? "1" : "0")
    }

    /// "Never show me as busy".
    public static func transparent(_ transparent: Bool) -> DAVProposedProperty {
        let value = DAVQualifiedName(DAVQualifiedName.caldav, transparent ? "transparent" : "opaque")
        return .init(.scheduleTransparency, value: .elements([DAVElement(value)]))
    }

    public static func muted(_ muted: Bool) -> DAVProposedProperty {
        .init(.disableAlarmNotifications, muted ? "1" : "0")
    }
}

// MARK: - Trash bin

extension DAVClient {
    /// The deleted events and tasks of a home. By REPORT: a PROPFIND answers 501. Deleted
    /// calendars are in ``calendarHome(_:)``.
    public func trashedObjects(in bin: CalendarTrashBin) async throws -> [TrashedCalendarObject] {
        let objects = bin.url.appending(path: "objects", directoryHint: .isDirectory)
        let body = DAVRequestBody.calendarQuery([
            .getetag, .calendarData, .trashedCalendarURI, .trashedSourceCalendarURI, .trashedOwnerPrincipal,
            .deletedAt, .delegator,
        ])
        return try await report(objects, body: body, depth: .one).responses.compactMap { resource in
            guard let calendarData = resource.calendarData, let calendarURI = resource.value(.trashedCalendarURI)
            else { return nil }
            return TrashedCalendarObject(
                url: resolve(href: resource.href),
                calendarData: calendarData,
                calendarURI: calendarURI,
                sourceCalendarURI: resource.value(.trashedSourceCalendarURI),
                ownerPrincipal: resource.value(.trashedOwnerPrincipal),
                delegator: resource.value(.delegator),
                deletedAt: resource.date(.deletedAt)
            )
        }
    }

    /// Puts a deleted object or calendar back where it was. `url` is
    /// ``TrashedCalendarObject/url`` or the deleted calendar's own address.
    public func restore(_ url: URL, from bin: CalendarTrashBin) async throws {
        try await move(url, to: bin.url.appending(path: "restore/file", directoryHint: .notDirectory))
    }
}

// MARK: - Reading properties

extension DAVQualifiedName {
    fileprivate func isDAV(anyOf names: String...) -> Bool {
        namespace == Self.dav && names.contains(name)
    }
}

extension DAVResource {
    /// Text without the whitespace around it; nil when missing or empty.
    func value(_ name: DAVQualifiedName) -> String? {
        property(name)?.text?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Nil only when the server did not answer the property. Answered but empty is how it
    /// writes false.
    fileprivate func flag(_ name: DAVQualifiedName) -> Bool? {
        guard property(name) != nil else { return nil }
        let text = value(name)
        return text == "1" || text == "true"
    }

    fileprivate func date(_ name: DAVQualifiedName) -> Date? {
        value(name).flatMap { try? Date($0, strategy: .iso8601) }
    }
}
