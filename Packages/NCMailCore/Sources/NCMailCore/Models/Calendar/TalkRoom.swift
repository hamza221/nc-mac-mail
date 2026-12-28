// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// A Talk conversation, reduced to what linking one to an event needs.
///
/// **Not checked against a server.** The development server has no Talk, so the shape is read
/// from `lib/ResponseDefinitions.php` (`TalkRoom`) of `nextcloud/spreed` at `stable33`, and no
/// fixture exists. Record one before relying on it.
public struct TalkRoom: Decodable, Sendable, Hashable {
    /// The conversation's address is `/index.php/call/{token}`.
    public let token: String
    public let displayName: String
    /// 1 one-to-one, 2 group, 3 public, 4 changelog, 5 former one-to-one, 6 note to self.
    public let type: Int
    /// The login's own role: 1 owner, 2 moderator, 3 user.
    public let participantType: Int
    /// `event` for a conversation made for one meeting.
    public let objectType: String
    /// Seconds since 1970, for sorting.
    public let lastActivity: Int?

    /// Only an owner or moderator may add people.
    public var canAddParticipants: Bool { participantType == 1 || participantType == 2 }
}

/// Somebody in a conversation, reduced to what making them a moderator needs. As unchecked as
/// ``TalkRoom``, read from `docs/participant.md` of `nextcloud/spreed`.
public struct TalkParticipant: Decodable, Sendable, Hashable {
    /// The participant's number in this conversation.
    public let attendeeId: Int
    /// The user id, when ``actorType`` is `users`.
    public let actorId: String
    public let actorType: String
}

/// Where Talk looks up someone who is being added.
public enum TalkParticipantSource: String, Encodable, Sendable {
    case users, groups, emails, circles
}
