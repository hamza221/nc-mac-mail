// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

/// A `VALARM`, as a value. It wraps its component, so an alarm another client wrote keeps the
/// lines this app does not know.
public struct ICalAlarm: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case display
        case audio
        case email
        /// A kind this app does not offer, kept as written.
        case other(String)

        public init(rawValue: String) {
            switch rawValue.uppercased() {
            case "DISPLAY": self = .display
            case "AUDIO": self = .audio
            case "EMAIL": self = .email
            default: self = .other(rawValue)
            }
        }

        public var rawValue: String {
            switch self {
            case .display: "DISPLAY"
            case .audio: "AUDIO"
            case .email: "EMAIL"
            case .other(let value): value
            }
        }
    }

    public enum Trigger: Sendable, Equatable {
        case beforeOrAfterStart(ICalDuration)
        case beforeOrAfterEnd(ICalDuration)
        case at(ICalDateTime)
    }

    public var component: ICalComponent

    public init(component: ICalComponent) {
        self.component = component
    }

    /// A new alarm. RFC 5545 requires a description for a display alarm, and a description, a
    /// summary and somebody to write to for an email one.
    public init(
        action: Action, trigger: Trigger, description: String? = nil, summary: String? = nil, attendees: [String] = []
    ) {
        component = ICalComponent(name: "VALARM")
        component.addProperty(DirectoryProperty(name: "ACTION", value: action.rawValue))
        self.trigger = trigger
        if let description {
            component.addProperty(DirectoryProperty(name: "DESCRIPTION", value: ContentLine.escape(description)))
        }
        if let summary {
            component.addProperty(DirectoryProperty(name: "SUMMARY", value: ContentLine.escape(summary)))
        }
        for attendee in attendees {
            component.addProperty(DirectoryProperty(name: "ATTENDEE", value: ICalendar.calendarAddress(attendee)))
        }
    }

    public var action: Action? {
        get { component.property("ACTION").map { Action(rawValue: $0.rawValue) } }
        set {
            guard let newValue, newValue != action else { return }
            component.setProperty("ACTION", to: newValue.rawValue)
        }
    }

    /// Nil when the line cannot be read; such an alarm never fires here and is not rewritten.
    public var trigger: Trigger? {
        get {
            guard let property = component.property("TRIGGER") else { return nil }
            if let duration = ICalDuration(property.rawValue) {
                let related = property.parameter("RELATED")?.values.first
                return related?.caseInsensitiveCompare("END") == .orderedSame
                    ? .beforeOrAfterEnd(duration) : .beforeOrAfterStart(duration)
            }
            let time = ICalDateTime(property: property)
            return time.wall == nil ? nil : .at(time)
        }
        set {
            guard let newValue, newValue != trigger else { return }
            switch newValue {
            case .beforeOrAfterStart(let duration):
                component.setProperty("TRIGGER", to: duration.rawValue)
            case .beforeOrAfterEnd(let duration):
                component.setProperty(
                    "TRIGGER", to: duration.rawValue,
                    parameters: [DirectoryParameter(name: "RELATED", values: ["END"])])
            case .at(let time):
                component.setProperty(
                    "TRIGGER", to: time.raw,
                    parameters: [DirectoryParameter(name: "VALUE", values: ["DATE-TIME"])]
                        + time.property("TRIGGER").parameters)
            }
        }
    }

    /// Times it sounds again after the first, `interval` apart.
    public var repetitions: (count: Int, interval: ICalDuration)? {
        guard let count = component.property("REPEAT").flatMap({ Int($0.rawValue) }), count > 0,
            let interval = component.duration
        else { return nil }
        return (count, interval)
    }
}

/// One moment an alarm of an occurrence goes off.
public struct ICalAlarmTime: Sendable, Equatable {
    public let alarm: ICalAlarm
    public let date: Date
}

extension ICalOccurrence {
    /// When the alarms of this occurrence go off, earliest first.
    ///
    /// An alarm at a fixed moment answers the same date for every occurrence of a series, so a
    /// caller that schedules several occurrences keeps one of each date.
    public var alarmTimes: [ICalAlarmTime] {
        component.alarms.flatMap { alarm -> [ICalAlarmTime] in
            guard let first = firstTime(of: alarm) else { return [] }
            var stamps = [first]
            if let (count, interval) = alarm.repetitions {
                // The bound is ours: a reminder that sounds a hundred times has made its point,
                // and REPEAT comes from whoever sent the invitation.
                let step = interval.days * CivilTime.secondsPerDay + interval.seconds
                stamps += (1...min(count, 100)).map { first + $0 * step }
            }
            return stamps.map { ICalAlarmTime(alarm: alarm, date: Date(timeIntervalSince1970: TimeInterval($0))) }
        }
        .sorted { $0.date < $1.date }
    }

    private func firstTime(of alarm: ICalAlarm) -> Int? {
        let anchor: Int
        let distance: ICalDuration
        switch alarm.trigger {
        case nil: return nil
        case .at(let time):
            guard let wall = time.wall else { return nil }
            if time.raw.hasSuffix("Z") { return wall }
            // The RFC only allows UTC here. A time in the event's own zone is the likeliest
            // meaning of anything else.
            let zone = time.timeZoneID.flatMap(TimeZone.init(identifier:)).map(ICalZone.system)
            return (zone ?? (form.isInstant ? form.zone : displayZone)).instant(ofWall: wall)
        case .beforeOrAfterStart(let duration): (anchor, distance) = (shownStart, duration)
        case .beforeOrAfterEnd(let duration): (anchor, distance) = (shownEnd, duration)
        }
        // For an all-day event the distance is measured on the clock: "at 9:00 that day" stays
        // 9:00 on the day the clocks change.
        let stamp = form.adding(distance, to: anchor)
        return form.isInstant ? stamp : displayZone.instant(ofWall: stamp)
    }
}

extension ICalComponent {
    /// The `VALARM`s of an event or task. Setting them leaves other nested components alone.
    public var alarms: [ICalAlarm] {
        get { components("VALARM").map(ICalAlarm.init(component:)) }
        set { replaceComponents("VALARM", with: newValue.map(\.component)) }
    }
}
