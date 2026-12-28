// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// Writing the `VTIMEZONE` RFC 5545 §3.6.5 asks for beside every `TZID`. The system knows the
/// zones, so the rules are read off its offset changes
/// ([ADR-0211](../../../../../docs/decisions/0211-a-vtimezone-is-read-off-the-system-zone.md)).
extension ICalendar {
    /// Adds a `VTIMEZONE` for each zone the object names and does not carry. One that is there
    /// stays as it is, and so does a name the system does not know.
    public mutating func addMissingTimeZones() {
        let carried = Set(timezones.compactMap { $0.property("TZID")?.rawValue })
        var missing: [(id: String, zone: TimeZone)] = []
        for id in root.components.flatMap(\.zoneNames)
        where !carried.contains(id) && !missing.contains(where: { $0.id == id }) {
            if let zone = TimeZone(identifier: id) { missing.append((id, zone)) }
        }
        guard !missing.isEmpty, let bounds = bounds() else { return }
        let start = CivilTime.seconds(bounds.firstStart)
        let end = bounds.lastEnd.map { CivilTime.seconds($0) }
        let place = root.components.lastIndex { $0.isNamed("VTIMEZONE") }.map { $0 + 1 } ?? 0
        root.components.insert(
            contentsOf: missing.map { .timeZone($0.zone, id: $0.id, from: start, to: end) }, at: place)
    }
}

extension ICalEdit {
    /// The same edit with every zone it names in it.
    public func addingMissingTimeZones() -> ICalEdit {
        func complete(_ calendar: ICalendar) -> ICalendar {
            var calendar = calendar
            calendar.addMissingTimeZones()
            return calendar
        }
        return switch self {
        case .updated(let calendar): .updated(complete(calendar))
        case .split(let original, let future): .split(original: complete(original), future: complete(future))
        case .deleted: .deleted
        }
    }
}

extension ICalComponent {
    fileprivate func isNamed(_ name: String) -> Bool { self.name.caseInsensitiveCompare(name) == .orderedSame }

    /// Every `TZID` parameter, nested components included. A `VTIMEZONE` has the name as a
    /// property, so it is not among them.
    fileprivate var zoneNames: [String] {
        properties.compactMap { $0.parameter("TZID")?.values.first } + components.flatMap(\.zoneNames)
    }

    /// The zone as a `VTIMEZONE` that is right from before `start` until after `end`, or for good
    /// when there is no end and the zone changes by a rule.
    static func timeZone(_ zone: TimeZone, id: String, from start: Int, to end: Int?) -> ICalComponent {
        let year = 366 * CivilTime.secondsPerDay
        // Over a year before, so that each kind of change has happened once by then. The weekdays
        // of the dates repeat after 28 years: a rule that held that long is the rule.
        let first = start - year - 30 * CivilTime.secondsPerDay
        let endless = CivilTime.day(year: 2060, month: 1, day: 1) * CivilTime.secondsPerDay
        let last = min(max(start + 30 * year, (end ?? endless) + year), CivilTime.lastWall)
        let changes = OffsetChange.all(in: zone, from: first, to: last)

        var component = ICalComponent(name: "VTIMEZONE")
        component.addProperty(DirectoryProperty(name: "TZID", value: id))
        if changes.first.map({ $0.instant > start }) ?? true {
            let offset = zone.offset(at: first)
            let wall = first < 0 ? first : 0
            component.components.append(
                .observance("STANDARD", from: offset, to: offset, onsets: [wall], rule: nil))
        }
        var kinds: [OffsetChange.Kind] = []
        for change in changes where !kinds.contains(change.kind) { kinds.append(change.kind) }
        for kind in kinds {
            let onsets = changes.filter { $0.kind == kind }.map(\.wall)
            let name = kind.isDaylight ? "DAYLIGHT" : "STANDARD"
            let (single, rule) = YearlyRule.split(onsets, until: last - year)
            if !single.isEmpty {
                component.components.append(
                    .observance(name, from: kind.before, to: kind.after, onsets: single, rule: nil))
            }
            if let rule {
                component.components.append(
                    .observance(name, from: kind.before, to: kind.after, onsets: [rule.first], rule: rule.text))
            }
        }
        return component
    }

    private static func observance(
        _ name: String, from before: Int, to after: Int, onsets: [Int], rule: String?
    ) -> ICalComponent {
        func offset(_ seconds: Int) -> String {
            let size = abs(seconds)
            let parts = [size / 3_600, size / 60 % 60] + (size % 60 == 0 ? [] : [size % 60])
            return (seconds < 0 ? "-" : "+") + parts.map { ($0 < 10 ? "0" : "") + String($0) }.joined()
        }
        var component = ICalComponent(name: name)
        func add(_ name: String, _ value: String) {
            component.addProperty(DirectoryProperty(name: name, value: value))
        }
        add("TZOFFSETFROM", offset(before))
        add("TZOFFSETTO", offset(after))
        add("DTSTART", CivilTime.dateTimeText(onsets[0]))
        if onsets.count > 1 { add("RDATE", onsets.dropFirst().map(CivilTime.dateTimeText).joined(separator: ",")) }
        if let rule { add("RRULE", rule) }
        return component
    }
}

extension TimeZone {
    fileprivate func offset(at instant: Int) -> Int {
        secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(instant)))
    }
}

/// One moment a zone's offset changes.
private struct OffsetChange {
    struct Kind: Equatable {
        var before: Int
        var after: Int
        var isDaylight: Bool
    }

    var instant: Int
    var kind: Kind
    /// The clock that is about to be changed, which is how an onset is written.
    var wall: Int { instant + kind.before }

    /// Found by looking once a week and halving the week in which the offset is another one.
    /// `nextDaylightSavingTimeTransition` promises only daylight saving; zones also move for good.
    static func all(in zone: TimeZone, from start: Int, to end: Int) -> [OffsetChange] {
        var changes: [OffsetChange] = []
        var before = zone.offset(at: start)
        for week in stride(from: start, to: end, by: 7 * CivilTime.secondsPerDay) {
            let next = week + 7 * CivilTime.secondsPerDay
            let after = zone.offset(at: next)
            guard after != before else { continue }
            var (low, high) = (week, next)
            while high - low > 1 {
                let middle = (low + high) / 2
                if zone.offset(at: middle) == before { low = middle } else { high = middle }
            }
            let isDaylight = zone.isDaylightSavingTime(for: Date(timeIntervalSince1970: TimeInterval(high)))
            changes.append(
                OffsetChange(instant: high, kind: Kind(before: before, after: after, isDaylight: isDaylight)))
            before = after
        }
        return changes
    }
}

/// "The last Sunday of March at 02:00", found in a list of such moments.
private struct YearlyRule {
    var first: Int
    var text: String

    /// The onsets that follow no rule, and the rule all later ones follow. Only a rule that still
    /// holds at `end` counts: anything else is a list of dates.
    static func split(_ onsets: [Int], until end: Int) -> (single: [Int], rule: YearlyRule?) {
        guard let last = onsets.last, last >= end else { return (onsets, nil) }
        let dates = onsets.map { CivilTime.components(ofDay: CivilTime.floorDiv($0, CivilTime.secondsPerDay)) }
        func isAlike(_ index: Int) -> Bool {
            let (one, other) = (onsets[index], last)
            return dates[index].month == dates[dates.count - 1].month
                && CivilTime.floorMod(one, CivilTime.secondsPerDay)
                    == CivilTime.floorMod(other, CivilTime.secondsPerDay)
                && weekday(one) == weekday(other)
        }
        var start = onsets.count - 1
        var days = dates[start].day...dates[start].day
        while start > 0, isAlike(start - 1), dates[start - 1].year == dates[start].year - 1 {
            let day = dates[start - 1].day
            let wider = min(days.lowerBound, day)...max(days.upperBound, day)
            guard wider.count <= 7 else { break }
            days = wider
            start -= 1
        }
        // Fewer could be a coincidence, as in Morocco, where the changes follow the moon.
        guard onsets.count - start >= 5 else { return (onsets, nil) }

        let code = ICalWeekday(rawValue: weekday(last))?.code ?? ""
        let followed = dates[start...]
        let isLast = followed.allSatisfy { $0.day > CivilTime.daysInMonth(year: $0.year, month: $0.month) - 7 }
        let position = (days.lowerBound - 1) / 7
        let day =
            if isLast {
                "BYDAY=-1" + code
            } else if position == (days.upperBound - 1) / 7 {
                "BYDAY=\(position + 1)" + code
            } else {
                // "The Friday before the last Sunday" and the like: seven days, one of them right.
                "BYMONTHDAY=" + (days.lowerBound..<days.lowerBound + 7).map(String.init).joined(separator: ",")
                    + ";BYDAY=" + code
            }
        return (
            Array(onsets[..<start]),
            YearlyRule(first: onsets[start], text: "FREQ=YEARLY;BYMONTH=\(dates[start].month);" + day)
        )
    }

    private static func weekday(_ wall: Int) -> Int {
        CivilTime.weekday(ofDay: CivilTime.floorDiv(wall, CivilTime.secondsPerDay))
    }
}
