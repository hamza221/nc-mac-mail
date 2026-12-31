// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailCore
internal import OSLog

/// The CardDAV/CalDAV/WebDAV client, behind the same transport seam as
/// `MailClient` and holding the same credential protocol.
///
/// A value type with no mutable state, like `MailClient`, and with one
/// deliberate difference: **no automatic retry**. The contacts/calendar sync
/// engine (WS-24) owns its schedule, a multistatus is expensive to repeat on a
/// guess, and nothing here is latency-critical. See
/// `docs/architecture/networking.md#dav-ws-17`.
public struct DAVClient: Sendable {
    public let server: URL
    private let credentials: any MailCredentials
    private let transport: any MailTransport
    private let userAgent: String

    /// - Parameters:
    ///   - server: the instance root, e.g. `https://cloud.example.com`.
    ///   - credentials: login name and app password — the same values
    ///     `MailClient` signs with.
    ///   - transport: swapped for a fake in tests.
    public init(
        server: URL,
        credentials: any MailCredentials,
        transport: any MailTransport = URLSessionTransport(),
        clientVersion: String = MailClient.defaultVersion
    ) {
        self.server = server
        self.credentials = credentials
        self.transport = transport
        userAgent = "Nextcloud Mail (macOS)/\(clientVersion)"
    }

    /// `{server}/remote.php/dav/`, where discovery starts.
    public var davRoot: URL {
        server.appending(path: "remote.php/dav", directoryHint: .isDirectory)
    }

    /// A multistatus `href` (host-relative) as an absolute URL.
    public func resolve(href: String) -> URL {
        URL(string: href, relativeTo: server)?.absoluteURL
            ?? server.appending(path: href, directoryHint: .inferFromPath)
    }

    // MARK: - Core verbs

    public func propfind(
        _ url: URL,
        depth: DAVDepth,
        properties: [DAVQualifiedName]
    ) async throws -> [DAVResource] {
        let (data, _) = try await send(
            method: "PROPFIND",
            url: url,
            depth: depth,
            body: DAVRequestBody.propfind(properties)
        )
        return try DAVMultistatusParser.parse(data).responses
    }

    /// A raw REPORT, for the callers (calendar queries, future filters) whose
    /// body this client has no builder for yet.
    public func report(_ url: URL, body: Data, depth: DAVDepth = .zero) async throws -> DAVMultistatus {
        let (data, _) = try await send(method: "REPORT", url: url, depth: depth, body: body)
        return try DAVMultistatusParser.parse(data)
    }

    /// RFC 6578 `sync-collection`. Pass nil for the initial sync; pass the
    /// previous answer's token afterwards.
    ///
    /// Nextcloud answers a *truncated* sync as a 207 with an extra response for
    /// the collection itself carrying status 507 — not as an HTTP 507
    /// (measured; fixture `dav-sync-truncated.xml`). `truncated` is that mark;
    /// the caller loops with `newToken` until it clears.
    public func syncCollection(_ url: URL, token: String?) async throws -> DAVSyncChanges {
        let multistatus = try await report(url, body: DAVRequestBody.syncCollection(token: token))
        guard let newToken = multistatus.syncToken, !newToken.isEmpty else {
            throw DAVError.invalidResponse("sync-collection answered without a sync-token")
        }

        var changed: [DAVResource] = []
        var removed: [URL] = []
        var truncated = false
        let collectionPath = url.path(percentEncoded: true)
        for response in multistatus.responses {
            switch response.status {
            case 507:
                // The truncation mark on the collection itself.
                truncated = true
            case 404:
                removed.append(resolve(href: response.href))
            default:
                // sabre lists the collection itself on some answers; a member
                // is anything that is not the collection URL.
                let responsePath =
                    URL(string: response.href, relativeTo: server)?
                    .path(percentEncoded: true) ?? response.href
                if responsePath != collectionPath {
                    changed.append(response)
                }
            }
        }
        return DAVSyncChanges(changed: changed, removed: removed, newToken: newToken, truncated: truncated)
    }

    /// CardDAV multiget: etag plus the full vCard for each href, one request.
    public func addressbookMultiget(_ url: URL, hrefs: [String]) async throws -> [DAVResource] {
        try await report(url, body: DAVRequestBody.addressbookMultiget(hrefs: hrefs), depth: .one)
            .responses
    }

    /// CalDAV multiget: etag plus the full iCalendar object for each href.
    public func calendarMultiget(_ url: URL, hrefs: [String]) async throws -> [DAVResource] {
        try await report(url, body: DAVRequestBody.calendarMultiget(hrefs: hrefs), depth: .one)
            .responses
    }

    /// PUT, returning the new ETag **when the server sent one**. A present ETag
    /// is good for `If-Match` but does not prove the server stored our bytes:
    /// Nextcloud re-serves a vCard 4.0 as normalised 3.0 yet answers the md5 of
    /// the bytes we sent, against RFC 6352 §6.3.2.3 (measured). nil means
    /// "refetch before trusting the local copy".
    ///
    /// `createOnly` sends `If-None-Match: *`: a create that would overwrite an object
    /// someone else put at that name fails with ``DAVError/preconditionFailed``.
    ///
    /// `scheduleReply: false` sends RFC 6638 §8.1 `Schedule-Reply: F`: the server stores
    /// an attendee's change to a scheduling object without mailing the organiser a REPLY —
    /// the header the web's iMIP card sends when "Send a reply to the organizer" is off.
    @discardableResult
    public func put(
        _ url: URL,
        data: Data,
        contentType: String,
        ifMatch: String? = nil,
        createOnly: Bool = false,
        scheduleReply: Bool = true
    ) async throws -> String? {
        var headers: [String: String] = ["Content-Type": contentType]
        if let ifMatch { headers["If-Match"] = ifMatch }
        if createOnly { headers["If-None-Match"] = "*" }
        if !scheduleReply { headers["Schedule-Reply"] = "F" }
        let (_, response) = try await send(method: "PUT", url: url, headers: headers, body: data)
        return response.value(forHTTPHeaderField: "ETag")
    }

    /// `permanently` skips the calendar trash bin (`X-NC-CalDAV-No-Trashbin`). It is also how
    /// a calendar already in the trash is removed for good; an event in the trash has an
    /// address of its own there and needs only a plain delete.
    public func delete(_ url: URL, ifMatch: String? = nil, permanently: Bool = false) async throws {
        var headers: [String: String] = [:]
        if let ifMatch { headers["If-Match"] = ifMatch }
        if permanently { headers["X-NC-CalDAV-No-Trashbin"] = "1" }
        _ = try await send(method: "DELETE", url: url, headers: headers, body: nil)
    }

    /// RFC 4918 MOVE of an event or a contact. The ETag survives it.
    ///
    /// Never overwrites. ``DAVError/preconditionFailed`` therefore means one of three things:
    /// something is at `destination` already, `ifMatch` no longer holds, or `url` is gone
    /// (measured). A `destination` in a collection that already has the UID is
    /// ``DAVError/uidConflict(href:)``.
    public func move(_ url: URL, to destination: URL, ifMatch: String? = nil) async throws {
        var headers = ["Destination": destination.absoluteString, "Overwrite": "F"]
        if let ifMatch { headers["If-Match"] = ifMatch }
        _ = try await send(method: "MOVE", url: url, headers: headers, body: nil)
    }

    /// RFC 5689 extended MKCOL — how an addressbook or calendar is created.
    /// `resourceTypes` is `[.addressbook]` or `[.calendar]`; `d:collection` is
    /// implied. Initial properties (displayname, supported component set) ride
    /// along in the same request.
    public func mkcolExtended(
        _ url: URL,
        resourceTypes: [DAVQualifiedName],
        properties: [DAVProposedProperty] = []
    ) async throws {
        _ = try await send(
            method: "MKCOL",
            url: url,
            body: DAVRequestBody.mkcolExtended(resourceTypes: resourceTypes, properties: properties)
        )
    }

    /// PROPPATCH. The 207 answer grades each property separately; any failed
    /// property throws, because a rename that silently did not happen is the
    /// kind of bug a user reports weeks later.
    public func proppatch(
        _ url: URL,
        set: [DAVProposedProperty],
        remove: [DAVQualifiedName] = []
    ) async throws {
        let (data, _) = try await send(
            method: "PROPPATCH",
            url: url,
            body: DAVRequestBody.proppatch(set: set, remove: remove)
        )
        let multistatus = try DAVMultistatusParser.parse(data)
        for response in multistatus.responses {
            for propstat in response.propstats where !(200...299).contains(propstat.status) {
                let name = propstat.properties.keys.first?.description ?? "unknown"
                throw DAVError.propertyUpdateFailed(status: propstat.status, property: name)
            }
        }
    }

    /// Nextcloud's `oc:share` POST on an addressbook or calendar collection.
    /// `principal` is `principal:principals/users/<id>` (or a groups path).
    public func share(_ url: URL, with principal: String, readOnly: Bool = false) async throws {
        _ = try await send(
            method: "POST",
            url: url,
            headers: ["Content-Type": "application/xml; charset=utf-8"],
            body: DAVRequestBody.share(principal: principal, readOnly: readOnly)
        )
    }

    /// The owner of an address book or a calendar takes a share back. A sharee who no longer
    /// wants it deletes it from their own home instead.
    public func unshare(_ url: URL, from principal: String) async throws {
        _ = try await send(method: "POST", url: url, body: DAVRequestBody.unshare(principal: principal))
    }

    /// Who a collection is shared with now. Worth asking after a share, because the server skips
    /// one it does not allow and still answers 200 (measured).
    public func shares(of url: URL) async throws -> [CalendarShare] {
        try await propfind(url, depth: .zero, properties: [.invite]).first?.shares ?? []
    }

    // MARK: - Contacts app extras (WS-35)

    /// Web Contacts' favourite toggle on one card: PROPPATCH `nc:favorite` to `"1"`, or
    /// remove it. The vCard and its ETag are untouched (measured).
    public func setFavorite(_ url: URL, _ favorite: Bool) async throws {
        if favorite {
            try await proppatch(url, set: [DAVProposedProperty(.favorite, "1")])
        } else {
            try await proppatch(url, set: [], remove: [.favorite])
        }
    }

    /// The Contacts app's social-avatar route: the *server* downloads the picture from
    /// `network` (`gravatar`, `mastodon`, … — the card's `X-SOCIALPROFILE` type) and writes it
    /// into the card's `PHOTO`, which the next `sync-collection` brings into the mirror.
    /// Verified live 2026-10-04: basic auth plus `OCS-APIRequest` passes the CSRF check, the
    /// answer is 200 `[]` (fixture `contacts-social-avatar.json`).
    public func fetchSocialAvatar(network: String, addressBookURI: String, contactUID: String) async throws {
        let url = server.appending(path: "index.php/apps/contacts/api/v1/social/avatar")
            .appending(path: network)
            .appending(path: addressBookURI)
            .appending(path: contactUID)
        _ = try await send(
            method: "PUT", url: url, headers: Self.appHeaders, body: nil)
    }

    /// Whether the server's weekly job updates pictures from social networks for this login.
    /// `"null"` is what the Contacts app answers before the first choice, and means off.
    public func updatesPicturesFromSocialNetworks() async throws -> Bool {
        let (data, _) = try await send(method: "GET", url: socialSettingURL, headers: Self.appHeaders, body: nil)
        guard let value = try? JSONDecoder().decode(String?.self, from: data) else {
            throw DAVError.invalidResponse("the social picture setting is not a string")
        }
        return value == "yes"
    }

    public func setUpdatesPicturesFromSocialNetworks(_ enabled: Bool) async throws {
        var headers = Self.appHeaders
        headers["Content-Type"] = "application/json"
        _ = try await send(
            method: "PUT", url: socialSettingURL, headers: headers,
            body: try JSONEncoder().encode(["allow": enabled ? "yes" : "no"]))
    }

    private var socialSettingURL: URL {
        server.appending(path: "index.php/apps/contacts/api/v1/social/config/user/enableSocialSync")
    }

    /// `OCS-APIRequest` is what passes the CSRF check of an app's route.
    private static let appHeaders = ["OCS-APIRequest": "true", "Accept": "application/json"]

    // MARK: - Principal discovery

    /// RFC 5397: who am I, as a principal URL.
    public func currentUserPrincipal() async throws -> URL {
        let resources = try await propfind(davRoot, depth: .zero, properties: [.currentUserPrincipal])
        guard let href = resources.first?.firstHref(.currentUserPrincipal) else {
            throw DAVError.invalidResponse("no current-user-principal on the DAV root")
        }
        return resolve(href: href)
    }

    /// The homes hanging off a principal: where the addressbooks and calendars
    /// live. Either can be absent — a server without the Calendar app still
    /// answers the CardDAV half.
    public func homeSets(of principal: URL) async throws -> DAVHomeSets {
        let resources = try await propfind(
            principal,
            depth: .zero,
            properties: [.addressbookHomeSet, .calendarHomeSet]
        )
        let addressbook = resources.first?.firstHref(.addressbookHomeSet).map { resolve(href: $0) }
        let calendar = resources.first?.firstHref(.calendarHomeSet).map { resolve(href: $0) }
        return DAVHomeSets(addressbookHome: addressbook, calendarHome: calendar)
    }

    /// The whole discovery, as one call: principal, then home sets.
    public func discoverHomeSets() async throws -> DAVHomeSets {
        try await homeSets(of: currentUserPrincipal())
    }

    // MARK: - Machinery

    func send(
        method: String,
        url: URL,
        depth: DAVDepth? = nil,
        headers: [String: String] = [:],
        body: Data?
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(credentials.basicAuthorizationHeader, forHTTPHeaderField: "Authorization")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        // Same rule as MailClient: a session cookie would drag CSRF checks in.
        request.httpShouldHandleCookies = false
        if let depth {
            request.setValue(depth.rawValue, forHTTPHeaderField: "Depth")
        }
        if isInsideCalendar(url) {
            request.setValue("On", forHTTPHeaderField: Self.webcalCachingHeader)
        }
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if let body {
            request.httpBody = body
            if headers["Content-Type"] == nil {
                request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
            }
        }

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let error as MailError {
            // The shared transport wraps connection failures in MailError;
            // unwrap so DAV callers get one error vocabulary.
            if case .transport(let underlying) = error {
                throw DAVError.transport(underlying)
            }
            throw DAVError.transport(error)
        } catch let error as DAVError {
            throw error
        } catch {
            throw DAVError.transport(error)
        }

        guard (200...299).contains(response.statusCode) || response.statusCode == 207 else {
            // Status and method only — never the URL, which carries the login.
            DAVLog.dav.debug(
                "\(method, privacy: .public) answered \(response.statusCode, privacy: .public)")
            throw DAVError.status(response.statusCode, data: data)
        }
        return (data, response)
    }
}

extension DAVClient {
    /// Makes the server treat a subscription as a calendar with objects in it. Without it a
    /// subscription refuses `sync-collection` (403, measured).
    static let webcalCachingHeader = "X-NC-CalDAV-Webcal-Caching"

    /// Whether `url` is a calendar or something in one. A calendar *home* is left out on
    /// purpose: there the header changes which properties a subscription has, so
    /// ``calendarHome(_:)`` asks both ways (ADR-0176).
    private func isInsideCalendar(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: true)
        guard let range = path.range(of: "/remote.php/dav/calendars/") else { return false }
        return path[range.upperBound...].split(separator: "/").count >= 2
    }
}

/// Logging for the DAV layer. The vocabulary is a verb and a status code;
/// URLs, bodies and headers never appear because hrefs carry the login name.
enum DAVLog {
    static let dav = Logger(subsystem: "com.nextcloud.mail", category: "dav")
}
