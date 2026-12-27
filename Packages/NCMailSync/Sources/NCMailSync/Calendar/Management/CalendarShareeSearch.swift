// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import NCMailCore
internal import NCMailNet

/// Whom a calendar can be shared with, asked the way the web client asks: people and groups are
/// principals, teams and people elsewhere are the sharing app's.
struct CalendarShareeSearch: Sendable {
    let dav: DAVClient
    let client: MailClient
    let snapshot: ServerSnapshot?

    /// - Parameter own: the login's principal, which is never offered.
    /// - Throws: only when people and groups could not be asked for. The other two are extras.
    func find(_ term: String, own: URL) async throws -> [CalendarSharee] {
        async let teams = teams(term)
        async let remote = remoteUsers(term)
        let people = try await dav.searchPrincipals(matching: term)
            .filter { $0.kind == .individual || $0.kind == .group }
            .filter { $0.url.path() != own.path() }
            .map { person in
                CalendarSharee(
                    // The server compares the name as it is, not as an address spells it.
                    principal: person.sharee.removingPercentEncoding ?? person.sharee,
                    url: person.kind == .individual ? person.url : nil,
                    name: person.displayName ?? person.url.lastPathComponent, email: person.email)
            }
        return people + (await teams) + (await remote)
    }

    private func teams(_ term: String) async -> [CalendarSharee] {
        guard ServerFeature.teams.isAvailable(on: snapshot) else { return [] }
        return await matches("circles", .calendarTeams(search: term)).compactMap { team in
            guard let id = team.value.string("shareWith") else { return nil }
            return CalendarSharee(principal: "principal:principals/circles/" + id, name: team.label ?? id)
        }
    }

    private func remoteUsers(_ term: String) async -> [CalendarSharee] {
        guard ServerFeature.federatedCalendarSharing.isAvailable(on: snapshot) else { return [] }
        return await matches("remotes", .calendarRemoteUsers(search: term)).compactMap { user in
            guard let address = user.value.string("shareWith") else { return nil }
            return CalendarSharee(
                principal: "principal:principals/remote-users/" + Data(address.utf8).base64EncodedString(),
                name: user.label ?? address, email: address)
        }
    }

    /// The exact matches of one kind, then the others.
    private func matches(
        _ kind: String, _ endpoint: Endpoint<OCSResponse<AnyJSON>>
    ) async -> [(label: String?, value: [String: AnyJSON])] {
        guard let data = try? await client.get(endpoint).data.objectValue else { return [] }
        return [data["exact"]?.objectValue?[kind], data[kind]].flatMap { list -> [AnyJSON] in
            guard case .array(let items)? = list else { return [] }
            return items
        }
        .compactMap { item in
            guard let fields = item.objectValue, let value = fields["value"]?.objectValue else { return nil }
            return (fields.string("label"), value)
        }
    }
}

extension Endpoint where Response == OCSResponse<AnyJSON> {
    private static func calendarSharees(
        _ name: String, search: String, itemType: String, extra: [URLQueryItem]
    ) -> Endpoint<OCSResponse<AnyJSON>> {
        Endpoint(
            name: name, method: .get, base: .server,
            encodedPath: "ocs/v2.php/apps/files_sharing/api/v1/sharees",
            query: [
                URLQueryItem(name: "format", value: "json"), URLQueryItem(name: "itemType", value: itemType),
                URLQueryItem(name: "search", value: search), URLQueryItem(name: "perPage", value: "200"),
            ] + extra,
            isRetryable: true)
    }

    static func calendarTeams(search: String) -> Endpoint<OCSResponse<AnyJSON>> {
        calendarSharees("calendarTeams", search: search, itemType: "principals", extra: [])
    }

    /// `lookup` would ask Nextcloud's public directory about every letter typed.
    static func calendarRemoteUsers(search: String) -> Endpoint<OCSResponse<AnyJSON>> {
        calendarSharees(
            "calendarRemoteUsers", search: search, itemType: "calendar",
            extra: ["4", "6", "9"].map { URLQueryItem(name: "shareType[]", value: $0) }
                + [URLQueryItem(name: "lookup", value: "false")])
    }
}
