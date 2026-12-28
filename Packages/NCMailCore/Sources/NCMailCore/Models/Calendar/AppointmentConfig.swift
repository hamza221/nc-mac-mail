// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// The part of an appointment configuration its owner edits, and the whole body of a create
/// or an update. Durations are seconds.
public struct AppointmentSettings: Codable, Sendable, Hashable {
    public enum Visibility: String, Codable, Sendable {
        /// Listed on the user's public booking page.
        case `public` = "PUBLIC"
        /// Bookable by whoever has the link.
        case `private` = "PRIVATE"
    }

    public var name: String
    public var description: String?
    public var location: String?
    public var visibility: Visibility
    /// The last path component of the calendar that bookings go to.
    public var targetCalendarUri: String
    /// Other calendars whose events block a slot.
    public var calendarFreeBusyUris: [String]
    public var availability: AppointmentAvailability?
    /// Unix times between which it can be booked; nil for no limit.
    public var start: Int?
    public var end: Int?
    public var length: Int
    /// Distance between the starts of two offered slots, at least 300.
    public var increment: Int
    public var preparationDuration: Int
    public var followupDuration: Int
    /// The shortest notice a booking may give.
    public var timeBeforeNextSlot: Int
    public var dailyMax: Int?
    /// How far ahead can be booked.
    public var futureLimit: Int?
    public var createTalkRoom: Bool

    public init(
        name: String,
        description: String? = nil,
        location: String? = nil,
        visibility: Visibility = .private,
        targetCalendarUri: String,
        calendarFreeBusyUris: [String] = [],
        availability: AppointmentAvailability,
        start: Int? = nil,
        end: Int? = nil,
        length: Int,
        increment: Int,
        preparationDuration: Int = 0,
        followupDuration: Int = 0,
        timeBeforeNextSlot: Int = 0,
        dailyMax: Int? = nil,
        futureLimit: Int? = nil,
        createTalkRoom: Bool = false
    ) {
        self.name = name
        self.description = description
        self.location = location
        self.visibility = visibility
        self.targetCalendarUri = targetCalendarUri
        self.calendarFreeBusyUris = calendarFreeBusyUris
        self.availability = availability
        self.start = start
        self.end = end
        self.length = length
        self.increment = increment
        self.preparationDuration = preparationDuration
        self.followupDuration = followupDuration
        self.timeBeforeNextSlot = timeBeforeNextSlot
        self.dailyMax = dailyMax
        self.futureLimit = futureLimit
        self.createTalkRoom = createTalkRoom
    }

    private enum CodingKeys: String, CodingKey {
        case name, description, location, visibility, targetCalendarUri, calendarFreeBusyUris, availability
        case start, end, length, increment, preparationDuration, followupDuration, timeBeforeNextSlot
        case dailyMax, futureLimit, createTalkRoom
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        // The server's parameter is not nullable, unlike the field it answers with.
        try container.encode(description ?? "", forKey: .description)
        try container.encode(location, forKey: .location)
        try container.encode(visibility, forKey: .visibility)
        try container.encode(targetCalendarUri, forKey: .targetCalendarUri)
        try container.encode(calendarFreeBusyUris, forKey: .calendarFreeBusyUris)
        try container.encode(availability, forKey: .availability)
        try container.encode(start, forKey: .start)
        try container.encode(end, forKey: .end)
        try container.encode(length, forKey: .length)
        try container.encode(increment, forKey: .increment)
        try container.encode(preparationDuration, forKey: .preparationDuration)
        try container.encode(followupDuration, forKey: .followupDuration)
        try container.encode(timeBeforeNextSlot, forKey: .timeBeforeNextSlot)
        try container.encode(dailyMax, forKey: .dailyMax)
        try container.encode(futureLimit, forKey: .futureLimit)
        try container.encode(createTalkRoom, forKey: .createTalkRoom)
    }
}

/// The weekly hours bookings are offered in.
public struct AppointmentAvailability: Codable, Sendable, Hashable {
    public enum Weekday: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
        case monday = "MO"
        case tuesday = "TU"
        case wednesday = "WE"
        case thursday = "TH"
        case friday = "FR"
        case saturday = "SA"
        case sunday = "SU"
    }

    /// Two Unix times on one day of some week. Only their weekday and time of day in
    /// ``timezoneId`` count.
    public struct Slot: Codable, Sendable, Hashable {
        public var start: Int
        public var end: Int

        public init(start: Int, end: Int) {
            self.start = start
            self.end = end
        }
    }

    public var timezoneId: String
    public private(set) var slots: [Weekday: [Slot]]

    /// Days left out are written as empty: the server refuses a week with a day missing.
    public init(timezoneId: String, slots: [Weekday: [Slot]]) {
        self.timezoneId = timezoneId
        self.slots = Dictionary(uniqueKeysWithValues: Weekday.allCases.map { ($0, slots[$0] ?? []) })
    }
}

/// An appointment configuration as the server keeps it, and as its row does.
public struct AppointmentConfig: Codable, Sendable, Hashable, Identifiable {
    public let id: Int
    /// The booking page is `/index.php/apps/calendar/appointment/{token}`.
    public let token: String
    /// ``AppointmentSettings/length`` with the time before and after it.
    public let totalLength: Int
    public let settings: AppointmentSettings

    public init(id: Int, token: String, totalLength: Int, settings: AppointmentSettings) {
        self.id = id
        self.token = token
        self.totalLength = totalLength
        self.settings = settings
    }

    private enum CodingKeys: String, CodingKey {
        case id, token, totalLength
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        token = try container.decode(String.self, forKey: .token)
        totalLength = try container.decode(Int.self, forKey: .totalLength)
        settings = try AppointmentSettings(from: decoder)
    }

    /// One flat object, as it came.
    public func encode(to encoder: any Encoder) throws {
        try settings.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(token, forKey: .token)
        try container.encode(totalLength, forKey: .totalLength)
    }
}
