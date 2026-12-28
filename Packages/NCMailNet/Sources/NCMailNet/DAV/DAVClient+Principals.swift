// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailCore

// MARK: - Principals

extension DAVClient {
    public func principal(_ url: URL) async throws -> CalendarPrincipal {
        let resources = try await propfind(url, depth: .zero, properties: Self.principalProperties)
        guard let resource = resources.first else {
            throw DAVError.invalidResponse("no principal in the answer")
        }
        return principal(resource)
    }

    /// The hours somebody works, from their own scheduling inbox. Nil when they never set them.
    public func workingHours(inbox: URL) async throws -> AppointmentAvailability? {
        let resources = try await propfind(inbox, depth: .zero, properties: [.calendarAvailability])
        return try resources.first?.value(.calendarAvailability).flatMap { try ICalendar.parse($0).workingHours }
    }

    /// Everyone and everything whose name or email address contains `text`: users, groups,
    /// rooms and resources, told apart by ``CalendarPrincipal/kind``. What it finds is limited
    /// by the server's sharing settings.
    public func searchPrincipals(matching text: String) async throws -> [CalendarPrincipal] {
        try await searchPrincipals([(properties: [.displayname, .emailAddress], match: text)], anyOf: true)
    }

    /// Rooms that meet every criterion given.
    public func searchRooms(_ search: RoomSearch) async throws -> [CalendarPrincipal] {
        var criteria: [(properties: [DAVQualifiedName], match: String)] = []
        if let name = search.name { criteria.append(([.displayname], name)) }
        if let capacity = search.minimumCapacity { criteria.append(([.roomSeatingCapacity], String(capacity))) }
        if !search.features.isEmpty { criteria.append(([.roomFeatures], search.features.joined(separator: ","))) }
        if let type = search.type { criteria.append(([.roomType], type)) }
        // No criterion is a request the server refuses, and means every room.
        guard !criteria.isEmpty else { return try await allPrincipals(.rooms) }
        return try await searchPrincipals(criteria, anyOf: false).filter { $0.kind == .room }
    }

    /// Every room or resource. Empty on a server with no booking backend, which is how the
    /// room picker knows to stay hidden.
    public func allPrincipals(_ collection: CalendarPrincipalCollection) async throws -> [CalendarPrincipal] {
        let url = davRoot.appending(path: "principals", directoryHint: .isDirectory)
            .appending(path: collection.rawValue, directoryHint: .isDirectory)
        let own = url.path(percentEncoded: true)
        return try await propfind(url, depth: .one, properties: Self.principalProperties)
            .filter { resolve(href: $0.href).path(percentEncoded: true) != own }
            .map(principal)
    }

    private func searchPrincipals(
        _ criteria: [(properties: [DAVQualifiedName], match: String)],
        anyOf: Bool
    ) async throws -> [CalendarPrincipal] {
        let body = DAVRequestBody.principalSearch(criteria, anyOf: anyOf, properties: Self.principalProperties)
        return try await report(davRoot, body: body).responses.map(principal)
    }

    private static let principalProperties: [DAVQualifiedName] = [
        .displayname, .calendarUserType, .calendarUserAddressSet, .emailAddress, .language,
        .calendarHomeSet, .scheduleInboxURL, .scheduleOutboxURL, .scheduleDefaultCalendarURL,
        .roomType, .roomSeatingCapacity, .roomBuildingName, .roomBuildingAddress, .roomBuildingStory,
        .roomBuildingRoomNumber, .roomFeatures,
    ]

    private func principal(_ resource: DAVResource) -> CalendarPrincipal {
        let url = resolve(href: resource.href)
        let path = url.path(percentEncoded: true)
        let root = davRoot.path(percentEncoded: true)
        let relative = path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
        var principal = CalendarPrincipal(
            url: url, sharee: "principal:" + relative.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        principal.displayName = resource.value(.displayname)
        principal.kind = resource.value(.calendarUserType).flatMap { CalendarPrincipal.Kind(rawValue: $0.uppercased()) }
        principal.addresses =
            resource.property(.calendarUserAddressSet)?.hrefs.compactMap(CalendarAddress.email(fromMailto:)) ?? []
        principal.email = resource.value(.emailAddress)
        principal.language = resource.value(.language)
        principal.calendarHome = resource.firstHref(.calendarHomeSet).map(resolve(href:))
        principal.scheduleInbox = resource.firstHref(.scheduleInboxURL).map(resolve(href:))
        principal.scheduleOutbox = resource.firstHref(.scheduleOutboxURL).map(resolve(href:))
        principal.defaultCalendar = resource.firstHref(.scheduleDefaultCalendarURL).map(resolve(href:))
        if principal.kind == .room {
            principal.room = RoomDetails(
                type: resource.value(.roomType),
                seatingCapacity: resource.value(.roomSeatingCapacity).flatMap(Int.init),
                buildingName: resource.value(.roomBuildingName),
                buildingAddress: resource.value(.roomBuildingAddress),
                buildingStory: resource.value(.roomBuildingStory),
                roomNumber: resource.value(.roomBuildingRoomNumber),
                features: resource.value(.roomFeatures)?.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) } ?? []
            )
        }
        return principal
    }
}

// MARK: - Delegation

extension DAVClient {
    /// Who may act for `principal`, by what they may do.
    public func delegates(of principal: URL) async throws -> CalendarDelegates {
        async let readers = members(of: proxyGroup(of: principal, .read))
        async let writers = members(of: proxyGroup(of: principal, .write))
        return try await CalendarDelegates(readers: readers, writers: writers)
    }

    /// Replaces the whole group: the protocol has no "add one", so read
    /// ``delegates(of:)`` just before and send the list with the change made.
    public func setDelegates(_ delegates: [URL], of principal: URL, access: DelegateAccess) async throws {
        let hrefs = delegates.map { $0.path(percentEncoded: true) }
        try await proppatch(
            proxyGroup(of: principal, access),
            set: [DAVProposedProperty(.groupMemberSet, value: hrefs.isEmpty ? .empty : .hrefs(hrefs))])
    }

    /// The other direction: whose calendars `principal` may act on. The server answers this
    /// only for the login itself; for anyone else the property is 403 and this throws.
    public func delegators(of principal: URL) async throws -> [CalendarDelegator] {
        let resources = try await propfind(principal, depth: .zero, properties: [.groupMembership])
        guard let membership = resources.first?.property(.groupMembership) else {
            throw DAVError.forbidden(exception: nil, message: nil)
        }
        return membership.hrefs.compactMap { href in
            let group = resolve(href: href)
            guard let access = DelegateAccess(rawValue: group.lastPathComponent.replacing("calendar-proxy-", with: ""))
            else { return nil }
            return CalendarDelegator(principal: group.deletingLastPathComponent(), access: access)
        }
    }

    private func proxyGroup(of principal: URL, _ access: DelegateAccess) -> URL {
        principal.appending(path: "calendar-proxy-\(access.rawValue)", directoryHint: .isDirectory)
    }

    private func members(of group: URL) async throws -> [URL] {
        try await propfind(group, depth: .zero, properties: [.groupMemberSet])
            .first?.property(.groupMemberSet)?.hrefs.map(resolve(href:)) ?? []
    }
}
