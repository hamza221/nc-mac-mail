// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// When somebody of this server is away, as they set it.
public struct PersonAbsence: Codable, Sendable, Hashable {
    /// `2027-01-10`: a day wherever one reads it.
    public var firstDay: String
    /// The last day away, itself included.
    public var lastDay: String
    /// One line.
    public var status: String?
    public var message: String?
    public var replacementUserId: String?
    public var replacementUserDisplayName: String?

    public init(
        firstDay: String, lastDay: String, status: String? = nil, message: String? = nil,
        replacementUserId: String? = nil, replacementUserDisplayName: String? = nil
    ) {
        self.firstDay = firstDay
        self.lastDay = lastDay
        self.status = status
        self.message = message
        self.replacementUserId = replacementUserId
        self.replacementUserDisplayName = replacementUserDisplayName
    }
}

/// A member of a team as the Calendar app lists them for an invitation.
public struct TeamAttendee: Decodable, Sendable, Hashable {
    public let commonName: String?
    /// Nil for a user without an address, who cannot be invited.
    public let email: String?
    /// The team's own address, which goes into `MEMBER`: `mailto:circle+…@…`.
    public let member: String?
}

/// `GET /ocs/v2.php/cloud/users/{id}`, reduced to the clock the person lives by.
public struct ServerUserDetails: Decodable, Sendable, Hashable {
    /// An identifier such as `Africa/Tunis`. Older servers do not say.
    public let timezone: String?
}
