// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailCore
public import NCMailStore

/// The families of `serverResult` row ``SchedulingSync`` writes, and how long each answers a
/// question by itself.
///
/// Not cases of ``ServerResultKind``: these are asked over CalDAV as well, and several questions of
/// one kind are one request.
public enum SchedulingKind: String, Sendable, CaseIterable {
    /// When one address is busy. Key: ``SchedulingKey/busy(_:in:)``; data ``BusyTimes``. `empty` means
    /// the server cannot say, which is not "free".
    case busyTimes
    /// People whose name or address contains a term. Key: ``SchedulingKey/search(_:)``; data
    /// `[FoundPrincipal]`.
    case principalSearch
    /// One principal. Key: its path as the calendar rows spell it; data ``FoundPrincipal``.
    case principal
    /// What the server knows about an address. Key: the address, lowercased; data ``PersonDetails``.
    /// `empty`: it is nobody of this server, or more than one.
    case personDetails
    /// Every room and resource. Key: ``SchedulingKey/all``; data `[BookableRoom]`.
    case rooms
    /// The login's own working hours, from the personal settings. Key: ``SchedulingKey/all``; data
    /// `AppointmentAvailability`. `empty`: they are not set.
    case workingHours
    /// The members of a team who can be invited. Key: the team's id; data `[TeamGuest]`.
    case teamGuests
    /// The conversations an event can be linked to. Key: ``SchedulingKey/all``; data
    /// `[TalkConversation]`.
    case talkConversations
    /// A conversation that was just made. Key: the caller's; data ``TalkConversation``.
    case talkCreated
    /// Who still has to be added to which conversation. Key: ``SchedulingKey/all``; data: addresses
    /// by token. Not an answer of the server: it is here so that it outlives the app.
    case talkWaiting

    /// In seconds.
    var expiry: Int64 {
        switch self {
        // Somebody may be accepting something else this minute.
        case .busyTimes, .talkConversations: 60
        case .principalSearch, .personDetails, .rooms, .workingHours, .teamGuests: 3_600
        case .principal: 86_400
        case .talkCreated, .talkWaiting: 0
        }
    }

    /// `empty` and `failed` are asked again sooner.
    func freshness(of payload: ServerResultPayload) -> Int64 {
        switch payload {
        case .ready: expiry
        // An unknown address stays unknown for longer than anybody has the editor open.
        case .empty: self == .busyTimes ? 900 : min(expiry, 900)
        case .failed: min(expiry, 30)
        }
    }
}

public enum SchedulingKey {
    public static let all = "all"

    public static func busy(_ address: String, in interval: DateInterval) -> String {
        let (start, end) = (Int64(interval.start.timeIntervalSince1970), Int64(interval.end.timeIntervalSince1970))
        return "\(address.lowercased())|\(start)|\(end)"
    }

    public static func search(_ term: String) -> String {
        term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// What a row of ``SchedulingKind`` says.
public enum SchedulingAnswer<Value: Decodable & Sendable>: Sendable {
    case ready(Value)
    /// The server answered that it does not know, or has none.
    case empty
    case failed

    public init(_ record: ServerResultRecord) {
        switch try? ServerResultPayload(payloadJSON: record.payloadJSON) {
        case .ready(let data):
            if let json = try? JSONEncoder().encode(data), let value = try? JSONDecoder().decode(Value.self, from: json)
            {
                self = .ready(value)
            } else {
                self = .failed
            }
        case .empty: self = .empty
        case .failed, nil: self = .failed
        }
    }

    public var value: Value? {
        if case .ready(let value) = self { value } else { nil }
    }
}

/// The stretches of an asked range in which somebody is not free, earliest first.
public struct BusyTimes: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, Hashable {
        case busy
        /// Said maybe, or did not answer yet.
        case tentative
        /// Away, or outside the hours they told the server.
        case unavailable
    }

    public struct Period: Codable, Sendable, Hashable {
        public var start: Date
        public var end: Date
        public var kind: Kind

        public init(start: Date, end: Date, kind: Kind) {
            self.start = start
            self.end = end
            self.kind = kind
        }
    }

    public var periods: [Period]

    public init(periods: [Period]) {
        self.periods = periods
    }

    /// Nil when the answer cannot be read, which has to stay "not known".
    init?(_ answer: FreeBusyAnswer) {
        guard answer.isKnown, let data = answer.calendarData,
            let reply = (try? ICalendar.parse(data))?.freeBusy.first
        else { return nil }
        periods = reply.periods.compactMap { period in
            let kind: Kind
            switch period.kind {
            case .free: return nil
            case .tentative: kind = .tentative
            case .unavailable: kind = .unavailable
            case .busy, .other: kind = .busy
            }
            return Period(start: period.range.lowerBound, end: period.range.upperBound, kind: kind)
        }
    }
}

/// A user of the server, as an attendee.
public struct FoundPrincipal: Codable, Sendable, Hashable {
    public var userId: String
    public var name: String?
    /// Nil when they have none, or the server does not tell. The server invites addresses only.
    public var email: String?

    public init(userId: String, name: String?, email: String?) {
        self.userId = userId
        self.name = name
        self.email = email
    }

    init(_ principal: CalendarPrincipal) {
        self.init(
            userId: principal.url.lastPathComponent, name: principal.displayName,
            email: principal.email ?? principal.addresses.first)
    }
}

/// What the server knows about somebody with an address here.
public struct PersonDetails: Codable, Sendable, Hashable {
    public var userId: String
    public var name: String?
    /// An identifier such as `Africa/Tunis`, for those who may read it.
    public var timeZone: String?
    /// The absence they have set, which can be over or still to come.
    public var absence: PersonAbsence?

    public init(userId: String, name: String?, timeZone: String?, absence: PersonAbsence?) {
        self.userId = userId
        self.name = name
        self.timeZone = timeZone
        self.absence = absence
    }
}

/// A room or a resource that can be put on an event.
public struct BookableRoom: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var email: String
    /// Otherwise a resource: a projector, a car.
    public var isRoom: Bool
    /// `meeting-room`, `lecture-hall`, `seminar-room`, or a word of the server's own.
    public var type: String?
    public var seats: Int?
    public var building: String?
    public var address: String?
    public var floor: String?
    public var number: String?
    /// `PROJECTOR`, `WHITEBOARD`… or words of the server's own.
    public var features: [String]

    public var id: String { email }

    public init(
        name: String, email: String, isRoom: Bool = true, type: String? = nil, seats: Int? = nil,
        building: String? = nil, address: String? = nil, floor: String? = nil, number: String? = nil,
        features: [String] = []
    ) {
        self.name = name
        self.email = email
        self.isRoom = isRoom
        self.type = type
        self.seats = seats
        self.building = building
        self.address = address
        self.floor = floor
        self.number = number
        self.features = features
    }

    /// Nil without an address: nothing can be booked without one.
    init?(_ principal: CalendarPrincipal) {
        guard let email = principal.email ?? principal.addresses.first, !email.isEmpty else { return nil }
        let room = principal.room
        self.init(
            name: principal.displayName ?? email, email: email, isRoom: principal.kind == .room, type: room?.type,
            seats: room?.seatingCapacity, building: room?.buildingName, address: room?.buildingAddress,
            floor: room?.buildingStory, number: room?.roomNumber, features: room?.features ?? [])
    }
}

/// A member of a team who has an address.
public struct TeamGuest: Codable, Sendable, Hashable {
    public var name: String?
    public var email: String
    /// What goes into `MEMBER` on their line.
    public var team: String?

    public init(name: String?, email: String, team: String?) {
        self.name = name
        self.email = email
        self.team = team
    }
}

/// A Talk conversation an event can have.
public struct TalkConversation: Codable, Sendable, Hashable, Identifiable {
    public var token: String
    public var name: String
    /// Whoever has the link can join.
    public var isPublic: Bool

    public var id: String { token }

    public init(token: String, name: String, isPublic: Bool) {
        self.token = token
        self.name = name
        self.isPublic = isPublic
    }

    init(_ room: TalkRoom) {
        self.init(token: room.token, name: room.displayName, isPublic: room.type == Self.publicType)
    }

    static let publicType = 3
    private static let groupType = 2

    /// The web client's rule: group and public conversations the user moderates, without those made for
    /// another event or for a password.
    static func canBeLinked(_ room: TalkRoom) -> Bool {
        guard room.canAddParticipants, room.objectType != "event" else { return false }
        return room.type == groupType || (room.type == publicType && room.objectType != "share:password")
    }
}
