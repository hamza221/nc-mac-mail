// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

/// When an event starts and ends, the way somebody types it: two clock readings, and the zone each
/// clock hangs in ([ADR-0210](../../../../../docs/decisions/0210-the-editor-writes-only-what-changed.md)).
///
/// A reading is a `Date` as if the clock were in GMT, so a date picker in GMT shows it. Another zone
/// then leaves the reading alone, as on the web: a meeting at 10:00 stays at 10:00.
public struct ICalEventTimes: Sendable, Hashable {
    public enum Zone: Sendable, Hashable {
        /// The same reading everywhere.
        case floating
        case utc
        /// A `TZID`.
        case named(String)

        public init(_ zone: TimeZone) {
            let isUTC = ["GMT", "UTC", "Etc/UTC", "Etc/GMT"].contains(zone.identifier)
            self = isUTC ? .utc : .named(zone.identifier)
        }

        init(_ time: ICalDateTime) {
            if time.raw.hasSuffix("Z") {
                self = .utc
            } else if let id = time.timeZoneID, !time.isDateOnly {
                self = .named(id)
            } else {
                self = .floating
            }
        }
    }

    /// Days only. The readings keep their time of day, for whoever changes their mind.
    public private(set) var isAllDay: Bool
    public private(set) var start: Date
    /// Of an all-day event, some time on its last day. `DTEND` is the day after.
    public private(set) var end: Date
    public private(set) var startZone: Zone
    public private(set) var endZone: Zone

    public init(start: Date, end: Date, isAllDay: Bool, zone: Zone) {
        self.isAllDay = isAllDay
        self.start = start
        self.end = max(start, end)
        startZone = zone
        endZone = zone
    }

    /// Nil for a component without a readable start.
    public init?(_ component: ICalComponent) {
        guard let first = component.property("DTSTART").map(ICalDateTime.init(property:)), let wall = first.wall else {
            return nil
        }
        isAllDay = first.isDateOnly
        startZone = Zone(first)
        start = Self.reading(wall)
        endZone = startZone
        end = start
        let day = CivilTime.secondsPerDay
        if let last = component.property("DTEND").map(ICalDateTime.init(property:)), let wall = last.wall {
            endZone = Zone(last)
            end = Self.reading(isAllDay ? wall - day : wall)
        } else if let length = component.duration {
            let days = isAllDay ? max(length.days + CivilTime.ceilDiv(length.seconds, day), 1) - 1 : length.days
            end = Self.reading(wall + days * day + (isAllDay ? 0 : length.seconds))
        }
        end = isAllDay ? max(start, end) : end
    }

    // MARK: - Editing

    /// A new start keeps the length.
    public mutating func setStart(_ reading: Date) {
        end = reading.addingTimeInterval(end.timeIntervalSince(start))
        start = reading
    }

    /// An end up to a day too early is on the next day, so that "22:00 to 01:00" can be typed. An
    /// even earlier one takes the start along.
    ///
    /// - Parameter calendar: the object, which can define zones of its own.
    public mutating func setEnd(_ reading: Date, in calendar: ICalendar = ICalendar()) {
        end = reading
        if isAllDay {
            if Self.day(end) < Self.day(start) { start = end }
        } else {
            let zones = ICalZones(calendar)
            let (from, to) = (instant(start, startZone, zones), instant(end, endZone, zones))
            guard to < from else { return }
            if to + CivilTime.secondsPerDay >= from {
                end = end.addingTimeInterval(TimeInterval(CivilTime.secondsPerDay))
            } else {
                start = Self.reading(form(startZone, zones).wall(to))
            }
        }
    }

    /// Moves the event to a stretch of time. Each end stays on the clock it was typed on, and an all-day
    /// event covers the days of `displayZone` that the stretch touches.
    public mutating func move(to interval: DateInterval, in calendar: ICalendar = ICalendar(), displayZone: TimeZone) {
        let display = ICalZone.system(displayZone)
        if isAllDay {
            let last = max(interval.start, interval.end.addingTimeInterval(-1))
            start = Self.reading(display.wall(at: CivilTime.seconds(interval.start)))
            end = Self.reading(display.wall(at: CivilTime.seconds(last)))
            return
        }
        let zones = ICalZones(calendar)
        func reading(_ date: Date, _ zone: Zone) -> Date {
            let form = form(zone, zones)
            let seconds = CivilTime.seconds(date)
            return Self.reading(form.isInstant ? form.wall(seconds) : display.wall(at: seconds))
        }
        start = reading(interval.start, startZone)
        end = reading(interval.end, endZone)
    }

    /// Either both ends hang in a zone or neither does (RFC 5545 §3.8.2.2).
    public mutating func setStartZone(_ zone: Zone, in calendar: ICalendar = ICalendar()) {
        startZone = zone
        if zone == .floating || endZone == .floating { endZone = zone }
        setEnd(end, in: calendar)
    }

    public mutating func setEndZone(_ zone: Zone, in calendar: ICalendar = ICalendar()) {
        endZone = zone
        if zone == .floating || startZone == .floating { startZone = zone }
        setEnd(end, in: calendar)
    }

    /// - Parameter zone: where an event that was only a date is to happen.
    public mutating func setAllDay(_ isOn: Bool, zone: Zone) {
        guard isOn != isAllDay else { return }
        isAllDay = isOn
        let midnight = { (reading: Date) in CivilTime.floorMod(CivilTime.seconds(reading), CivilTime.secondsPerDay) == 0
        }
        if isOn {
            // 22:00 to midnight is one day, not two.
            if end > start, midnight(end) { end = end.addingTimeInterval(-1) }
        } else {
            if startZone == .floating { (startZone, endZone) = (zone, zone) }
            if midnight(start), midnight(end) {
                start = start.addingTimeInterval(10 * 3_600)
                end = end.addingTimeInterval(11 * 3_600)
            }
        }
    }

    // MARK: - Reading

    /// The time that passes from start to end, with floating and all-day readings on the clock of
    /// `displayZone`.
    public func interval(in calendar: ICalendar = ICalendar(), displayZone: TimeZone) -> DateInterval {
        let zones = ICalZones(calendar)
        let display = ICalZone.system(displayZone)
        func date(_ wall: Int, _ zone: Zone) -> Date {
            let form = form(zone, zones)
            let instant = isAllDay || !form.isInstant ? display.instant(ofWall: wall) : form.stamp(ofWall: wall)
            return Date(timeIntervalSince1970: TimeInterval(instant))
        }
        let from = date(isAllDay ? Self.day(start) : CivilTime.seconds(start), startZone)
        let to = date(
            isAllDay ? Self.day(end) + CivilTime.secondsPerDay : CivilTime.seconds(end), endZone)
        return DateInterval(start: from, end: max(from, to))
    }

    /// The weekday, day and month of the start.
    public var startDay: (weekday: ICalWeekday, day: Int, month: Int, year: Int) {
        let day = CivilTime.floorDiv(CivilTime.seconds(start), CivilTime.secondsPerDay)
        let date = CivilTime.components(ofDay: day)
        // `weekday(ofDay:)` answers 0 to 6.
        return (ICalWeekday(rawValue: CivilTime.weekday(ofDay: day)) ?? .monday, date.day, date.month, date.year)
    }

    /// Whether both say the same. The time of day of an all-day event says nothing.
    public func isSameTime(as other: ICalEventTimes) -> Bool {
        startValue == other.startValue && endValue == other.endValue
    }

    // MARK: - Writing

    /// Writes what is different from `original`, which is what the component says now. A `DURATION`
    /// stays one while the length is the same.
    public func write(to component: inout ICalComponent, replacing original: ICalEventTimes) {
        if startValue != original.startValue { component.setTime(startValue, "DTSTART", after: "DTSTAMP") }
        guard component.property("DTEND") == nil else {
            if endValue != original.endValue { component.setTime(endValue, "DTEND", after: "DTSTART") }
            return
        }
        var moved = original
        if startZone != original.startZone, original.endZone == original.startZone { moved.endZone = startZone }
        moved.startZone = startZone
        moved.setStart(start)
        guard isAllDay != original.isAllDay || endValue != moved.endValue else { return }
        component.removeProperties("DURATION")
        component.setTime(endValue, "DTEND", after: "DTSTART")
    }

    /// Writes both ends onto an event that has no times yet.
    public func write(to component: inout ICalComponent) {
        component.setTime(startValue, "DTSTART", after: "DTSTAMP")
        component.setTime(endValue, "DTEND", after: "DTSTART")
    }

    var startValue: ICalDateTime { value(CivilTime.seconds(start), startZone) }
    var endValue: ICalDateTime {
        value(CivilTime.seconds(end) + (isAllDay ? CivilTime.secondsPerDay : 0), endZone)
    }

    private func value(_ wall: Int, _ zone: Zone) -> ICalDateTime {
        if isAllDay { return ICalDateTime(raw: CivilTime.dateText(wall), isDateOnly: true) }
        let text = CivilTime.dateTimeText(wall)
        return switch zone {
        case .floating: ICalDateTime(raw: text)
        case .utc: ICalDateTime(raw: text + "Z")
        case .named(let id): ICalDateTime(raw: text, timeZoneID: id)
        }
    }

    // MARK: - Pieces

    private static func reading(_ wall: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(wall)) }

    private static func day(_ reading: Date) -> Int {
        let wall = CivilTime.seconds(reading)
        return wall - CivilTime.floorMod(wall, CivilTime.secondsPerDay)
    }

    private func form(_ zone: Zone, _ zones: ICalZones) -> ICalForm {
        switch zone {
        case .floating: ICalForm()
        case .utc: .utc
        case .named(let id): zones.form(of: ICalDateTime(raw: "", timeZoneID: id))
        }
    }

    private func instant(_ reading: Date, _ zone: Zone, _ zones: ICalZones) -> Int {
        form(zone, zones).stamp(ofWall: CivilTime.seconds(reading))
    }
}

extension ICalDateTime {
    /// The reading `date` has on the clock in `zone`, for ``ICalEventTimes``.
    public static func reading(of date: Date, in zone: TimeZone) -> Date {
        Date(timeIntervalSince1970: TimeInterval(ICalZone.system(zone).wall(at: CivilTime.seconds(date))))
    }
}

extension ICalComponent {
    /// Keeps the line's other parameters while its zone and kind stay.
    fileprivate mutating func setTime(_ time: ICalDateTime, _ name: String, after previous: String) {
        let line = time.property(name)
        guard let index = properties.firstIndex(where: { $0.isNamed(name) }) else {
            let place = properties.firstIndex { $0.isNamed(previous) }.map { $0 + 1 } ?? properties.endIndex
            properties.insert(line, at: place)
            return
        }
        let old = ICalDateTime(property: properties[index])
        if old.timeZoneID == time.timeZoneID && old.isDateOnly == time.isDateOnly {
            properties[index].rawValue = time.raw
        } else {
            properties[index] = line
        }
    }
}
