// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

/// A Nextcloud release, compared number by number.
public struct ServerVersion: Sendable, Hashable, Comparable, Decodable, CustomStringConvertible {
    public var major: Int
    public var minor: Int
    public var micro: Int

    public init(_ major: Int, _ minor: Int = 0, _ micro: Int = 0) {
        self.major = major
        self.minor = minor
        self.micro = micro
    }

    /// `36.0.0`, as ``description`` writes it. Nil when it does not start with a number.
    public init?(_ string: String) {
        let numbers = string.split(separator: ".").map { Int($0) }
        guard let major = numbers.first ?? nil else { return nil }
        self.init(major, numbers.dropFirst().first.flatMap { $0 } ?? 0, numbers.dropFirst(2).first.flatMap { $0 } ?? 0)
    }

    public static func < (lhs: ServerVersion, rhs: ServerVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.micro) < (rhs.major, rhs.minor, rhs.micro)
    }

    public var description: String { "\(major).\(minor).\(micro)" }
}

/// `GET /ocs/v2.php/cloud/capabilities`, whole.
///
/// ``Capabilities`` keeps only what the mail app reads. This keeps everything, because what a
/// ``ServerFeature`` looks at is looked up later, in a row stored by an older version.
public struct ServerCapabilities: Decodable, Sendable, Hashable {
    public let version: ServerVersion
    public let capabilities: AnyJSON
}

/// One entry of `GET /ocs/v2.php/core/navigation/apps`, which lists the apps this user may
/// open. An app without a page of its own is not in it: Teams and Talk have a capability.
public struct NavigationApp: Decodable, Sendable, Hashable {
    /// The app the entry belongs to. `id` can be an entry the app made up, like a pinned page.
    public let app: String

    private enum CodingKeys: String, CodingKey {
        case app, id
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Older servers answer only the id, which for an app's main entry is the app's.
        app = try container.decodeIfPresent(String.self, forKey: .app) ?? container.decode(String.self, forKey: .id)
    }
}

/// What one server said about itself, at one moment, to one login (ADR-0151).
///
/// Always from two answers that both arrived. When a check fails there is no new snapshot, and
/// the previous one stays true.
public struct ServerSnapshot: Sendable, Hashable {
    public var version: ServerVersion
    /// Ids of the apps enabled for this user.
    public var apps: Set<String>
    /// The `capabilities` object as sent.
    public var capabilities: AnyJSON
    /// Features whose route answered 404, 405 or 501 since. A new check starts without any.
    public var refused: Set<ServerFeature>
    public var checkedAt: Date

    public init(
        version: ServerVersion,
        apps: Set<String>,
        capabilities: AnyJSON,
        refused: Set<ServerFeature> = [],
        checkedAt: Date
    ) {
        self.version = version
        self.apps = apps
        self.capabilities = capabilities
        self.refused = refused
        self.checkedAt = checkedAt
    }

    /// A stored row, column by column. Nil when the version or the capabilities cannot be
    /// read, which counts as never having checked. A refused feature this version of the app
    /// has no name for is left out: there is nothing here to hide.
    public init?(
        serverVersion: String,
        apps: [String],
        capabilitiesJSON: String,
        refusedFeatures: [String],
        checkedAt: Date
    ) {
        guard let version = ServerVersion(serverVersion),
            let capabilities = try? JSONDecoder().decode(AnyJSON.self, from: Data(capabilitiesJSON.utf8))
        else { return nil }
        self.init(
            version: version,
            apps: Set(apps),
            capabilities: capabilities,
            refused: Set(refusedFeatures.compactMap(ServerFeature.init(rawValue:))),
            checkedAt: checkedAt
        )
    }

    /// ``capabilities`` as text, for the row.
    public func capabilitiesJSON() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(capabilities), as: UTF8.self)
    }

    /// The capability at `path`, nil when the server does not have it.
    func capability(_ path: String...) -> AnyJSON? {
        path.reduce(capabilities as AnyJSON?) { $0?.objectValue?[$1] }
    }
}
