// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

/// RFC 5545 participation status. `other` keeps a value we do not model —
/// losing it would corrupt someone's delegation chain on the next write.
public enum ICalPartstat: Sendable, Equatable {
    case needsAction
    case accepted
    case declined
    case tentative
    case delegated
    case other(String)

    public init(rawValue: String) {
        switch rawValue.uppercased() {
        case "NEEDS-ACTION": self = .needsAction
        case "ACCEPTED": self = .accepted
        case "DECLINED": self = .declined
        case "TENTATIVE": self = .tentative
        case "DELEGATED": self = .delegated
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .needsAction: "NEEDS-ACTION"
        case .accepted: "ACCEPTED"
        case .declined: "DECLINED"
        case .tentative: "TENTATIVE"
        case .delegated: "DELEGATED"
        case .other(let value): value
        }
    }
}

/// One ATTENDEE or ORGANIZER line, read.
public struct ICalAttendee: Sendable, Equatable {
    public var property: DirectoryProperty

    public init(property: DirectoryProperty) {
        self.property = property
    }

    /// The calendar user address as written, usually `mailto:…`.
    public var uri: String { property.rawValue }

    /// The address with a `mailto:` prefix stripped, lowercased for matching.
    public var email: String? {
        let raw = property.rawValue
        guard raw.lowercased().hasPrefix("mailto:") else { return nil }
        return String(raw.dropFirst("mailto:".count)).lowercased()
    }

    public var commonName: String? { property.parameter("CN")?.values.first }
    public var role: String? { property.parameter("ROLE")?.values.first }
    public var rsvp: Bool {
        property.parameter("RSVP")?.values.first?.caseInsensitiveCompare("TRUE") == .orderedSame
    }
    public var partstat: ICalPartstat? {
        property.parameter("PARTSTAT")?.values.first.map(ICalPartstat.init(rawValue:))
    }
    /// The comment the Nextcloud clients attach to a participation answer,
    /// carried as an `X-RESPONSE-COMMENT` parameter on the ATTENDEE line
    /// (see nextcloud/mail's `Imip.vue`).
    public var responseComment: String? { property.parameter("X-RESPONSE-COMMENT")?.values.first }
}

/// DTSTART/DTEND/DUE in the four shapes RFC 5545 has: UTC (`…Z`), zoned (`TZID=`), floating
/// (a clock reading with no zone), or a bare date. The raw text always survives.
public struct ICalDateTime: Sendable, Equatable {
    public var raw: String
    public var timeZoneID: String?
    public var isDateOnly: Bool

    init(property: DirectoryProperty) {
        self.init(
            raw: property.rawValue,
            timeZoneID: property.parameter("TZID")?.values.first,
            isDateOnly: property.parameter("VALUE")?.values.first?.caseInsensitiveCompare("DATE") == .orderedSame)
    }

    init(raw: String, timeZoneID: String? = nil, isDateOnly: Bool = false) {
        self.raw = raw
        self.timeZoneID = timeZoneID
        self.isDateOnly = isDateOnly || (raw.utf8.count == 8 && !raw.contains("T"))
    }

    /// An instant, written in UTC.
    public static func utc(_ date: Date) -> ICalDateTime {
        ICalDateTime(raw: CivilTime.dateTimeText(CivilTime.seconds(date)) + "Z")
    }

    /// An instant, written as the clock in `zone` shows it. This is what an event that repeats
    /// must use: a series in UTC moves by an hour when the clocks change.
    public static func zoned(_ date: Date, in zone: TimeZone) -> ICalDateTime {
        let wall = ICalZone.system(zone).wall(at: CivilTime.seconds(date))
        return ICalDateTime(raw: CivilTime.dateTimeText(wall), timeZoneID: zone.identifier)
    }

    /// The clock reading of `date` in `zone`, tied to no zone: 07:30 wherever one wakes up.
    public static func floating(_ date: Date, in zone: TimeZone) -> ICalDateTime {
        ICalDateTime(raw: zoned(date, in: zone).raw)
    }

    /// The calendar day `date` falls on in `zone`.
    public static func allDay(_ date: Date, in zone: TimeZone) -> ICalDateTime {
        ICalDateTime(raw: String(zoned(date, in: zone).raw.prefix(8)), isDateOnly: true)
    }

    /// This value as a `DTSTART`, `DTEND`, `DUE`… line.
    public func property(_ name: String) -> DirectoryProperty {
        var parameters: [DirectoryParameter] = []
        if isDateOnly { parameters.append(DirectoryParameter(name: "VALUE", values: ["DATE"])) }
        if let timeZoneID { parameters.append(DirectoryParameter(name: "TZID", values: [timeZoneID])) }
        return DirectoryProperty(name: name, parameters: parameters, value: raw)
    }

    /// The clock reading, in seconds as if it were UTC. Nil when the text is not a time.
    var wall: Int? {
        CivilTime.parse(raw).map { isDateOnly ? $0.wall - CivilTime.floorMod($0.wall, 86_400) : $0.wall }
    }

    /// An absolute point in time, when this value alone defines one: UTC forms always, zoned
    /// forms when the system knows the TZID. A date-only value answers midnight in its zone (or
    /// UTC without one), and a floating time answers nil. `ICalendar.date(of:displayZone:)`
    /// resolves the rest, because it can see the object's `VTIMEZONE`s and the reader's zone.
    public var date: Date? {
        guard let wall else { return nil }
        let zone: ICalZone
        if raw.hasSuffix("Z") {
            zone = .utc
        } else if let timeZoneID {
            guard let known = TimeZone(identifier: timeZoneID) else { return nil }
            zone = .system(known)
        } else if isDateOnly {
            zone = .utc
        } else {
            return nil
        }
        return Date(timeIntervalSince1970: TimeInterval(zone.instant(ofWall: wall)))
    }
}

/// A VEVENT, as a value. Mutations return through `ICalendar.replaceEvent`.
public struct ICalEvent: Sendable, Equatable {
    public var component: ICalComponent

    public init(component: ICalComponent) {
        self.component = component
    }

    /// A new event. DTSTAMP is required by RFC 5545 and stamped here so a
    /// caller cannot forget it.
    public init(
        uid: String,
        summary: String,
        start: DirectoryProperty,
        end: DirectoryProperty? = nil,
        location: String? = nil,
        description: String? = nil,
        timestamp: Date = Date()
    ) {
        var event = ICalComponent(name: "VEVENT")
        event.addProperty(DirectoryProperty(name: "UID", value: ContentLine.escape(uid)))
        event.addProperty(DirectoryProperty(name: "DTSTAMP", value: ICalEvent.utcTimestamp(timestamp)))
        event.addProperty(start)
        if let end { event.addProperty(end) }
        event.addProperty(DirectoryProperty(name: "SUMMARY", value: ContentLine.escape(summary)))
        if let location {
            event.addProperty(DirectoryProperty(name: "LOCATION", value: ContentLine.escape(location)))
        }
        if let description {
            event.addProperty(DirectoryProperty(name: "DESCRIPTION", value: ContentLine.escape(description)))
        }
        event.addProperty(DirectoryProperty(name: "SEQUENCE", value: "0"))
        component = event
    }

    /// A DTSTART/DTEND/DUE property for an absolute time, in UTC.
    public static func dateTimeProperty(_ name: String, utc date: Date) -> DirectoryProperty {
        DirectoryProperty(name: name, value: utcTimestamp(date))
    }

    /// A DTSTART/DTEND/DUE property for an all-day date.
    public static func dateProperty(_ name: String, year: Int, month: Int, day: Int) -> DirectoryProperty {
        DirectoryProperty(
            name: name,
            parameters: [DirectoryParameter(name: "VALUE", values: ["DATE"])],
            value: String(format: "%04d%02d%02d", year, month, day)
        )
    }

    public var uid: String? { component.property("UID")?.decodedValue() }
    public var summary: String? { component.property("SUMMARY")?.decodedValue() }
    public var location: String? { component.property("LOCATION")?.decodedValue() }
    public var eventDescription: String? { component.property("DESCRIPTION")?.decodedValue() }
    public var status: String? { component.property("STATUS")?.rawValue }
    public var sequence: Int { component.property("SEQUENCE").flatMap { Int($0.rawValue) } ?? 0 }
    public var start: ICalDateTime? { component.property("DTSTART").map(ICalDateTime.init) }
    public var end: ICalDateTime? { component.property("DTEND").map(ICalDateTime.init) }
    public var recurrenceRule: String? { component.property("RRULE")?.rawValue }
    public var recurrence: ICalRecurrence? {
        get { component.recurrence }
        set { component.recurrence = newValue }
    }
    public var organizer: ICalAttendee? { component.property("ORGANIZER").map(ICalAttendee.init) }
    public var attendees: [ICalAttendee] { component.properties("ATTENDEE").map(ICalAttendee.init) }
    /// The event-level copy of a participation comment (the web client writes
    /// both this and the attendee parameter).
    public var comment: String? { component.property("COMMENT")?.decodedValue() }

    public func attendee(matching email: String) -> ICalAttendee? {
        let needle = email.lowercased()
        return attendees.first { $0.email == needle }
    }

    /// What the Nextcloud Mail web client does when the user answers an
    /// invitation: PARTSTAT on the matching ATTENDEE, the comment both as an
    /// `X-RESPONSE-COMMENT` parameter there and as a COMMENT property. RSVP is
    /// cleared because the question has been answered.
    public mutating func setParticipation(of email: String, to partstat: ICalPartstat, comment: String? = nil) {
        let needle = email.lowercased()
        for (index, property) in component.properties.enumerated()
        where property.isNamed("ATTENDEE") && ICalAttendee(property: property).email == needle {
            var parameters = property.parameters.filter {
                $0.name.caseInsensitiveCompare("PARTSTAT") != .orderedSame
                    && $0.name.caseInsensitiveCompare("RSVP") != .orderedSame
                    && $0.name.caseInsensitiveCompare("X-RESPONSE-COMMENT") != .orderedSame
            }
            parameters.append(DirectoryParameter(name: "PARTSTAT", values: [partstat.rawValue]))
            if let comment {
                parameters.append(DirectoryParameter(name: "X-RESPONSE-COMMENT", values: [comment]))
            }
            component.properties[index] = DirectoryProperty(
                group: property.group,
                name: property.name,
                parameters: parameters,
                value: property.rawValue
            )
        }
        if let comment {
            component.setProperty("COMMENT", to: ContentLine.escape(comment))
        }
    }

    static func utcTimestamp(_ date: Date) -> String { ICalDateTime.utc(date).raw }
}

/// A VTODO, as a value. The accessors mirror `ICalEvent` where VTODO shares
/// the property.
public struct ICalTodo: Sendable, Equatable {
    public var component: ICalComponent

    public init(component: ICalComponent) {
        self.component = component
    }

    /// A new task.
    public init(uid: String, summary: String, due: DirectoryProperty? = nil, timestamp: Date = Date()) {
        var todo = ICalComponent(name: "VTODO")
        todo.addProperty(DirectoryProperty(name: "UID", value: ContentLine.escape(uid)))
        todo.addProperty(DirectoryProperty(name: "DTSTAMP", value: ICalEvent.utcTimestamp(timestamp)))
        todo.addProperty(DirectoryProperty(name: "SUMMARY", value: ContentLine.escape(summary)))
        if let due { todo.addProperty(due) }
        todo.addProperty(DirectoryProperty(name: "STATUS", value: "NEEDS-ACTION"))
        component = todo
    }

    public var uid: String? { component.property("UID")?.decodedValue() }
    public var summary: String? { component.property("SUMMARY")?.decodedValue() }
    public var status: String? { component.property("STATUS")?.rawValue }
    public var start: ICalDateTime? { component.property("DTSTART").map(ICalDateTime.init) }
    public var recurrence: ICalRecurrence? {
        get { component.recurrence }
        set { component.recurrence = newValue }
    }
    public var due: ICalDateTime? { component.property("DUE").map(ICalDateTime.init) }
    public var percentComplete: Int? {
        component.property("PERCENT-COMPLETE").flatMap { Int($0.rawValue) }
    }
}
