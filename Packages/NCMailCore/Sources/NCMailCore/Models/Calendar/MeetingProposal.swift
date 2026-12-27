// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

/// A meeting proposal: several dates, and who can make which.
///
/// One type both ways, as in the web client. A new proposal has no ids. A modified one goes
/// back with the ids it came with, because the server matches participants and dates by id and
/// treats one without as new. Votes are the participants': they are kept in the proposal's row and
/// never sent.
public struct MeetingProposal: Codable, Sendable, Hashable {
    /// The location that asks for a Talk conversation once a date is chosen. The web client's
    /// marker, the same in every language.
    public static let talkLocation = "Talk conversation"

    public var id: Int?
    /// Has to go back unchanged: it becomes the UID of the meeting.
    public var uuid: String?
    /// Plain text. The server refuses HTML in the title, description and location.
    public var title: String
    public var description: String?
    public var location: String?
    /// Minutes.
    public var duration: Int
    public var responseNotify: Bool
    public var participants: [Participant]
    public var dates: [ProposedDate]
    public private(set) var votes: [Vote]

    public init(
        title: String,
        description: String? = nil,
        location: String? = nil,
        duration: Int,
        responseNotify: Bool = true,
        participants: [Participant],
        dates: [ProposedDate]
    ) {
        self.title = title
        self.description = description
        self.location = location
        self.duration = duration
        self.responseNotify = responseNotify
        self.participants = participants
        self.dates = dates
        votes = []
    }

    public struct Participant: Codable, Sendable, Hashable {
        public enum Attendance: String, Codable, Sendable {
            case required = "R"
            case optional = "O"
        }

        public enum Status: String, Codable, Sendable {
            case pending = "P"
            case responded = "R"
        }

        /// Whether they have an account on this server. An internal participant also gets the
        /// proposed dates blocked in their calendar.
        public enum Realm: String, Codable, Sendable {
            case `internal` = "I"
            case external = "E"
        }

        public var id: Int?
        public var name: String?
        public var address: String
        public var attendance: Attendance
        public var status: Status
        public var realm: Realm

        public init(name: String?, address: String, attendance: Attendance = .required, realm: Realm) {
            self.name = name
            self.address = address
            self.attendance = attendance
            self.realm = realm
            status = .pending
        }
    }

    public struct ProposedDate: Codable, Sendable, Hashable {
        public var id: Int?
        public var date: Date

        public init(date: Date) {
            self.date = date
        }

        private enum CodingKeys: String, CodingKey {
            case id, date
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decodeIfPresent(Int.self, forKey: .id)
            date = try Date(container.decode(String.self, forKey: .date), strategy: .iso8601)
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(id, forKey: .id)
            try container.encode(date.formatted(.iso8601), forKey: .date)
        }
    }

    public struct Vote: Codable, Sendable, Hashable {
        public enum Answer: String, Codable, Sendable {
            case yes = "Y"
            case no = "N"
            case maybe = "M"
        }

        /// ``Participant/id``.
        public let participant: Int
        /// ``ProposedDate/id``.
        public let date: Int
        public let vote: Answer

        public init(participant: Int, date: Int, vote: Answer) {
            self.participant = participant
            self.date = date
            self.vote = vote
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, uuid, title, description, location, duration, responseNotify, participants, dates, votes
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(Int.self, forKey: .id)
        uuid = try container.decodeIfPresent(String.self, forKey: .uuid)
        // Nullable on the server: a proposal another client made may have neither.
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        duration = try container.decodeIfPresent(Int.self, forKey: .duration) ?? 0
        description = try container.decodeIfPresent(String.self, forKey: .description)
        location = try container.decodeIfPresent(String.self, forKey: .location)
        responseNotify = try container.decode(Bool.self, forKey: .responseNotify)
        participants = try container.decode([Participant].self, forKey: .participants)
        dates = try container.decode([ProposedDate].self, forKey: .dates)
        votes = try container.decodeIfPresent([Vote].self, forKey: .votes) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(id, forKey: .id)
        try container.encodeIfPresent(uuid, forKey: .uuid)
        try container.encode(title, forKey: .title)
        try container.encode(description, forKey: .description)
        try container.encode(location, forKey: .location)
        try container.encode(duration, forKey: .duration)
        try container.encode(responseNotify, forKey: .responseNotify)
        try container.encode(participants, forKey: .participants)
        try container.encode(dates, forKey: .dates)
        if !votes.isEmpty { try container.encode(votes, forKey: .votes) }
    }

    /// As a request carries it.
    public var withoutVotes: MeetingProposal {
        var copy = self
        copy.votes = []
        return copy
    }
}
