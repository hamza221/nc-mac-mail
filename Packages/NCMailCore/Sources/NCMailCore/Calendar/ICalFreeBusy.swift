// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

/// How a stretch of somebody's time is taken.
public enum ICalBusyKind: Sendable, Equatable {
    case free
    case busy
    case tentative
    case unavailable
    /// RFC 5545 §3.2.9 has unknown kinds treated as busy.
    case other(String)

    public init(rawValue: String) {
        switch rawValue.uppercased() {
        case "FREE": self = .free
        case "BUSY": self = .busy
        case "BUSY-TENTATIVE": self = .tentative
        case "BUSY-UNAVAILABLE": self = .unavailable
        default: self = .other(rawValue)
        }
    }
}

public struct ICalBusyPeriod: Sendable, Equatable {
    public var range: Range<Date>
    public var kind: ICalBusyKind
}

/// One person's `VFREEBUSY` answer.
public struct ICalFreeBusy: Sendable, Equatable {
    public var component: ICalComponent

    public init(component: ICalComponent) {
        self.component = component
    }

    /// Whose time this is.
    public var attendee: ICalAttendee? { component.property("ATTENDEE").map(ICalAttendee.init(property:)) }

    /// The stretches the server reported, earliest first. A period it did not report is free
    /// only because it answered at all: an attendee without an answer is unknown, never free.
    public var periods: [ICalBusyPeriod] {
        component.properties("FREEBUSY").flatMap { property -> [ICalBusyPeriod] in
            let kind = property.parameter("FBTYPE")?.values.first.map(ICalBusyKind.init(rawValue:)) ?? .busy
            return property.rawValue.split(separator: ",").compactMap { value in
                let parts = value.split(separator: "/", maxSplits: 1).map(String.init)
                // Always UTC in this property (RFC 5545 §3.8.2.6).
                guard parts.count == 2, let start = CivilTime.parse(parts[0])?.wall,
                    let end = CivilTime.parse(parts[1])?.wall
                        ?? ICalDuration(parts[1]).map({ ICalForm.utc.adding($0, to: start) }),
                    end > start
                else { return nil }
                let range =
                    Date(timeIntervalSince1970: TimeInterval(start))..<Date(timeIntervalSince1970: TimeInterval(end))
                return ICalBusyPeriod(range: range, kind: kind)
            }
        }
        .sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    public func isFree(during range: Range<Date>) -> Bool {
        !periods.contains { $0.kind != .free && $0.range.overlaps(range) }
    }
}

extension ICalendar {
    /// The answers in a scheduling reply. Empty when the server could not say, which it does for
    /// an address it does not know.
    public var freeBusy: [ICalFreeBusy] { root.components("VFREEBUSY").map(ICalFreeBusy.init(component:)) }

    /// The object to POST to the scheduling outbox to ask for the free and busy time of
    /// `attendees`. Addresses may be given with or without `mailto:`.
    public static func freeBusyRequest(
        organizer: String,
        attendees: [String],
        range: Range<Date>,
        uid: String = UUID().uuidString.lowercased(),
        timestamp: Date = Date()
    ) -> ICalendar {
        var request = ICalComponent(name: "VFREEBUSY")
        request.addProperty(DirectoryProperty(name: "UID", value: ContentLine.escape(uid)))
        request.addProperty(DirectoryProperty(name: "DTSTAMP", value: ICalEvent.utcTimestamp(timestamp)))
        request.addProperty(ICalDateTime.utc(range.lowerBound).property("DTSTART"))
        request.addProperty(ICalDateTime.utc(range.upperBound).property("DTEND"))
        request.addProperty(DirectoryProperty(name: "ORGANIZER", value: calendarAddress(organizer)))
        for attendee in attendees {
            request.addProperty(DirectoryProperty(name: "ATTENDEE", value: calendarAddress(attendee)))
        }
        var calendar = ICalendar(method: "REQUEST")
        calendar.root.components.append(request)
        return calendar
    }

    /// Addresses that already are URIs, `mailto:` or a principal path, stay as they are.
    static func calendarAddress(_ address: String) -> String {
        address.contains(":") || address.hasPrefix("/") ? address : "mailto:" + address
    }
}
