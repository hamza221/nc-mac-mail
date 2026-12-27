// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

extension ICalendar {
    /// `component`, a part of this object, at another time: what dragging it means.
    ///
    /// Each time stays written as it was: in its own zone, floating, or as a day. A `DURATION`
    /// stays one as long as it is still right. Hand the result to ``moving(_:to:scope:newUID:timestamp:)``.
    ///
    /// An all-day event given a time is written in UTC. Its object carries no `VTIMEZONE` to name,
    /// and only something that does not repeat can change this way.
    ///
    /// - Parameters:
    ///   - end: exclusive, for an all-day event the midnight after its last day. Nil keeps the length.
    ///   - displayZone: whose midnights an all-day start and end are.
    public func retimed(
        _ component: ICalComponent, start: Date, end: Date? = nil, isAllDay: Bool, displayZone: TimeZone
    ) -> ICalComponent {
        let zones = ICalZones(self)
        var result = component
        guard let timing = ICalTiming(component, zones: zones) else {
            // A task nobody planned yet. The web gives it a due time and no start.
            let form = isAllDay ? ICalForm.date : .utc
            result.write(
                component.isTask ? "DUE" : "DTSTART", form.stamp(at: start, displayZone: displayZone), in: form)
            return result
        }
        guard timing.form.isDate != isAllDay else {
            let form = timing.form
            let newStart = form.stamp(at: start, displayZone: displayZone)
            result.setTiming(
                start: newStart,
                end: end.map { form.stamp(at: $0, displayZone: displayZone) } ?? timing.end(ofStart: newStart),
                form: form, zones: zones)
            return result
        }

        let form = isAllDay ? ICalForm.date : .utc
        let newStart = form.stamp(at: start, displayZone: displayZone)
        if let only = component.onlyTimeOfTask {
            result.write(only, newStart, in: form)
            return result
        }
        for name in ["DTEND", "DUE", "DURATION"] { result.removeProperties(name) }
        result.write("DTSTART", newStart, in: form)
        if let end {
            result.setTiming(
                start: newStart, end: form.stamp(at: end, displayZone: displayZone), form: form, zones: zones)
        }
        return result
    }
}

extension ICalForm {
    /// `date` as this form counts: the instant, or what the clock in `displayZone` shows.
    fileprivate func stamp(at date: Date, displayZone: TimeZone) -> Int {
        let instant = CivilTime.seconds(date)
        guard !isInstant else { return instant }
        let wall = ICalZone.system(displayZone).wall(at: instant)
        return isDate ? wall - CivilTime.floorMod(wall, CivilTime.secondsPerDay) : wall
    }
}

extension ICalComponent {
    var isTask: Bool { name.caseInsensitiveCompare("VTODO") == .orderedSame }

    /// The one time of a task that has only one. It happens then, and has no length to change.
    fileprivate var onlyTimeOfTask: String? {
        guard isTask, property("DURATION") == nil else { return nil }
        switch (property("DTSTART"), property("DUE")) {
        case (_?, nil): return "DTSTART"
        case (nil, _?): return "DUE"
        default: return nil
        }
    }

    /// Writes when this happens, as few lines as that takes. `end` is exclusive.
    mutating func setTiming(start: Int, end: Int, form: ICalForm, zones: ICalZones) {
        if let only = onlyTimeOfTask, ICalTiming(self, zones: zones)?.end(ofStart: start) == end {
            write(only, start, in: form)
            return
        }
        write("DTSTART", start, in: form)
        guard ICalTiming(self, zones: zones)?.end(ofStart: start) != end else { return }
        let name = isTask ? "DUE" : "DTEND"
        // A flight lands in another zone than it left.
        var own = property(name).map { zones.form(of: ICalDateTime(property: $0)) } ?? form
        if own.isDate != form.isDate { own = form }
        removeProperties("DURATION")
        // A task is due on its last day, not on the day after it.
        let last = end - (isTask && own.isDate ? CivilTime.secondsPerDay : 0)
        write(name, own.isInstant == form.isInstant ? last : own.stamp(ofWall: form.wall(last)), in: own)
    }

    /// Rewrites one time in its place, and leaves the line's other parameters when it is still the
    /// same kind of time.
    fileprivate mutating func write(_ name: String, _ stamp: Int, in form: ICalForm) {
        let new = form.property(name, stamp)
        guard let index = properties.firstIndex(where: { $0.isNamed(name) }) else {
            let place =
                properties.firstIndex { name == "DTSTART" ? $0.isNamed("DUE") : $0.isNamed("DTSTART") }
                .map { name == "DTSTART" ? $0 : $0 + 1 }
            properties.insert(new, at: place ?? properties.endIndex)
            return
        }
        let isSameKind = ["TZID", "VALUE"].allSatisfy {
            new.parameter($0)?.values == properties[index].parameter($0)?.values
        }
        if isSameKind { properties[index].rawValue = new.rawValue } else { properties[index] = new }
    }
}
