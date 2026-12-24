// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

/// Where a wall clock hangs: a zone the system knows, or one the object defines itself.
enum ICalZone: Sendable, Equatable {
    case utc
    case system(TimeZone)
    case custom(ICalObservances)

    func offset(at instant: Int) -> Int {
        switch self {
        case .utc: 0
        case .system(let zone): zone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(instant)))
        case .custom(let table): table.offset(at: instant)
        }
    }

    func wall(at instant: Int) -> Int { instant + offset(at: instant) }

    /// The instant a wall clock shows `wall`. A time that happens twice in autumn is the first
    /// one; a time that spring skips is read with the offset before the change, so 02:30
    /// becomes 03:30 (RFC 5545 §3.3.5, and what the server does).
    func instant(ofWall wall: Int) -> Int {
        if case .utc = self { return wall }
        // No zone is a full day from UTC, so these two are on either side of the moment.
        let before = offset(at: wall - CivilTime.secondsPerDay)
        let after = offset(at: wall + CivilTime.secondsPerDay)
        let early = wall - before
        if before == after || offset(at: early) == before { return early }
        let late = wall - after
        return offset(at: late) == after ? late : early
    }
}

/// A `VTIMEZONE` flattened into its offset changes.
struct ICalObservances: Sendable, Equatable {
    private var onsets: [Int] = []
    private var offsets: [Int] = []
    private var initialOffset = 0

    /// Nil when no observance can be read; the caller then has no zone at all rather than a
    /// silently wrong one.
    init?(_ timezone: ICalComponent) {
        // Outlook starts its rules in 1601. Nobody opens a calendar there, and stopping at 2200
        // keeps the table finite: past it the last offset simply stays.
        let earliest = CivilTime.day(year: 1900, month: 1, day: 1) * CivilTime.secondsPerDay
        let latest = CivilTime.day(year: 2200, month: 1, day: 1) * CivilTime.secondsPerDay
        var changes: [(onset: Int, from: Int, to: Int)] = []
        for observance in timezone.components where ["STANDARD", "DAYLIGHT"].contains(observance.name.uppercased()) {
            guard let from = observance.property("TZOFFSETFROM").flatMap({ Self.seconds($0.rawValue) }),
                let to = observance.property("TZOFFSETTO").flatMap({ Self.seconds($0.rawValue) }),
                let start = observance.property("DTSTART").flatMap({ CivilTime.parse($0.rawValue)?.wall })
            else { continue }
            // Onsets are written in the wall clock that is about to end. A UTC `UNTIL` is moved
            // onto that clock to be compared with them.
            var walls = [start]
            if let raw = observance.property("RRULE")?.rawValue, case .rule(let rule) = ICalRecurrence(raw) {
                let until = rule.until.flatMap { CivilTime.parse($0.raw) }.map { $0.isUTC ? $0.wall + from : $0.wall }
                var iterator = ICalRuleIterator(rule: rule, start: start, zone: .utc, until: until)
                iterator.skip(to: earliest)
                while let wall = iterator.next(), wall < latest { walls.append(wall) }
            }
            for property in observance.properties("RDATE") {
                walls += property.rawValue.split(separator: ",").compactMap { CivilTime.parse(String($0))?.wall }
            }
            changes += walls.map { ($0 - from, from, to) }
        }
        guard !changes.isEmpty else { return nil }
        changes.sort { $0.onset < $1.onset }
        initialOffset = changes[0].from
        onsets = changes.map(\.onset)
        offsets = changes.map(\.to)
    }

    func offset(at instant: Int) -> Int {
        var low = 0
        var high = onsets.count
        while low < high {
            let middle = (low + high) / 2
            if onsets[middle] <= instant { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? initialOffset : offsets[low - 1]
    }

    /// `+0330`, `-0500` or `+013015`.
    private static func seconds(_ raw: String) -> Int? {
        guard let sign = raw.first, sign == "+" || sign == "-", let digits = Int(raw.dropFirst()) else { return nil }
        let value: Int
        switch raw.utf8.count {
        case 5: value = digits / 100 * 3_600 + digits % 100 * 60
        case 7: value = digits / 10_000 * 3_600 + digits / 100 % 100 * 60 + digits % 100
        default: return nil
        }
        guard value < CivilTime.secondsPerDay else { return nil }
        return sign == "-" ? -value : value
    }
}

/// How a time is written, and therefore what its number means: a real instant, or a position on
/// a wall clock (floating and all-day times, which are the same clock reading everywhere).
struct ICalForm: Sendable, Equatable {
    var isDate = false
    /// False for a floating time, an all-day date, and a `TZID` nothing can resolve: that one is
    /// read as floating, because its clock reading is the only thing we know to be true.
    var isInstant = false
    var zone = ICalZone.utc
    var timeZoneID: String?

    static let utc = ICalForm(isInstant: true)
    static let date = ICalForm(isDate: true)

    var parameters: [DirectoryParameter] {
        if isDate { return [DirectoryParameter(name: "VALUE", values: ["DATE"])] }
        return timeZoneID.map { [DirectoryParameter(name: "TZID", values: [$0])] } ?? []
    }

    func wall(_ stamp: Int) -> Int { isInstant ? zone.wall(at: stamp) : stamp }
    func stamp(ofWall wall: Int) -> Int { isInstant ? zone.instant(ofWall: wall) : wall }

    func text(_ stamp: Int) -> String {
        if isDate { return CivilTime.dateText(stamp) }
        let local = CivilTime.dateTimeText(wall(stamp))
        return isInstant && timeZoneID == nil ? local + "Z" : local
    }

    /// A property naming exactly `stamp`. The second 02:30 of an autumn night cannot be written
    /// in local time, so it is written in UTC.
    func property(_ name: String, _ stamp: Int) -> DirectoryProperty {
        let form = isInstant && zone.instant(ofWall: wall(stamp)) != stamp ? .utc : self
        return DirectoryProperty(name: name, parameters: form.parameters, value: form.text(stamp))
    }
}

/// The zones one iCalendar object can name.
struct ICalZones: Sendable {
    private var custom: [String: ICalZone] = [:]

    init(_ calendar: ICalendar) {
        for timezone in calendar.timezones {
            guard let id = timezone.property("TZID")?.rawValue, TimeZone(identifier: id) == nil else { continue }
            if let location = timezone.property("X-LIC-LOCATION")?.rawValue, let zone = TimeZone(identifier: location) {
                custom[id] = .system(zone)
            } else if let table = ICalObservances(timezone) {
                custom[id] = .custom(table)
            }
        }
    }

    func form(of time: ICalDateTime) -> ICalForm {
        if time.isDateOnly { return .date }
        if time.raw.hasSuffix("Z") { return .utc }
        guard let id = time.timeZoneID else { return ICalForm() }
        guard let zone = TimeZone(identifier: id).map(ICalZone.system) ?? custom[id] else {
            return ICalForm(timeZoneID: id)
        }
        return ICalForm(isInstant: true, zone: zone, timeZoneID: id)
    }

    /// `time` as a number comparable with the stamps of a series written in `series`. A value
    /// that names no zone takes the series' one.
    func stamp(of time: ICalDateTime, in series: ICalForm) -> Int? {
        guard let wall = time.wall else { return nil }
        let own = form(of: time)
        if own.isInstant { return series.isInstant ? own.stamp(ofWall: wall) : wall }
        return series.stamp(ofWall: wall)
    }
}

extension ICalendar {
    /// The instant of a time in this object. Floating and all-day times are clock readings, so
    /// they happen when the clock in `displayZone` shows them. A `TZID` is looked up in the
    /// system database, then in the object's own `VTIMEZONE`s.
    public func date(of time: ICalDateTime, displayZone: TimeZone) -> Date? {
        guard let wall = time.wall else { return nil }
        let form = ICalZones(self).form(of: time)
        let zone = form.isInstant ? form.zone : .system(displayZone)
        return Date(timeIntervalSince1970: TimeInterval(zone.instant(ofWall: wall)))
    }
}
