// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import NCMailCore

/// The three-way merge a 412 runs on a calendar object (ADR-0144).
///
/// The unit is one property of one component, and a component is named by its UID and the date
/// it replaces. Text, colour and reminders: what the user changed wins. When it happens is one
/// group: if both sides changed it, nothing is merged and the user chooses, because every other
/// answer emails the attendees a time nobody picked.
enum CalendarMerge {
    enum Side: Sendable { case mine, theirs }

    enum Outcome: Equatable {
        case merged(ICalendar)
        case timeConflict
    }

    /// - Parameters:
    ///   - base: the server's copy the edit started from.
    ///   - sent: versions of this same edit that went out before. One of them may have arrived
    ///     although its answer was lost. A value of theirs that is in there is our own doing: it is
    ///     no conflict, and ours to change back.
    ///   - schedule: whose dates to take when that has been decided. Nil stops on a conflict.
    static func merge(
        mine: ICalendar, onto theirs: ICalendar, base: ICalendar, sent: [ICalendar] = [], schedule: Side? = nil
    ) -> Outcome {
        let mineParts = Parts(mine)
        let theirParts = Parts(theirs)
        let known = [Parts(base)] + sent.map(Parts.init)
        let baseParts = known[0]
        var result: [ICalComponent] = []

        for key in theirParts.keys + mineParts.keys.filter({ theirParts[$0] == nil }) {
            let before = baseParts[key]
            switch (mineParts[key], theirParts[key]) {
            case (let mine?, let theirs?):
                guard
                    let merged = merge(
                        mine, onto: theirs, base: before ?? theirs, sent: known.dropFirst().compactMap { $0[key] },
                        schedule: schedule)
                else { return .timeConflict }
                result.append(merged)

            case (let mine?, nil):
                // Theirs has no such date. New here, or removed there.
                if schedule == .theirs { continue }
                if schedule == .mine || before == nil {
                    result.append(mine)
                } else if let before, !mine.hasSameContent(as: before) {
                    return .timeConflict
                }

            case (nil, let theirs?):
                // Mine has no such date. New there, or removed here.
                if schedule == .mine { continue }
                if schedule == .theirs || !known.contains(where: { $0[key] != nil }) {
                    result.append(theirs)
                } else if !known.contains(where: { $0[key].map { $0.schedule == theirs.schedule } ?? false }) {
                    return .timeConflict
                }

            case (nil, nil):
                continue
            }
        }
        return .merged(assemble(result, theirs: theirs, mine: mine))
    }

    /// Whether two objects say the same, whatever their time stamps say.
    static func haveSameContent(_ one: ICalendar, _ other: ICalendar) -> Bool {
        let (one, other) = (Parts(one), Parts(other))
        return Set(one.keys) == Set(other.keys)
            && one.keys.allSatisfy { key in
                guard let mine = one[key], let theirs = other[key] else { return false }
                return mine.hasSameContent(as: theirs)
            }
    }

    // MARK: - Components

    /// Nil when both sides changed the time.
    private static func merge(
        _ mine: ICalComponent, onto theirs: ICalComponent, base: ICalComponent, sent: [ICalComponent],
        schedule: Side?
    ) -> ICalComponent? {
        /// Whether to take my value of something: I changed it, or what they have is a value of
        /// mine that I have replaced since.
        func isMine<Value: Equatable>(_ value: (ICalComponent) -> Value) -> Bool {
            value(mine) != value(base) || sent.contains { value($0) == value(theirs) }
        }
        var result = theirs
        var takesMySchedule = isMine(\.schedule)
        if let schedule {
            takesMySchedule = schedule == .mine
        } else if takesMySchedule, mine.schedule != theirs.schedule,
            !([base] + sent).contains(where: { $0.schedule == theirs.schedule })
        {
            return nil
        }
        if takesMySchedule {
            for name in ICalComponent.scheduleNames where mine.lines(name) != result.lines(name) {
                result.replace(name, with: mine.properties(name))
            }
        }

        let all = [mine, base] + sent
        var seen = ICalComponent.scheduleNames.union(ICalComponent.bookkeeping).union(["ATTENDEE"])
        for name in all.flatMap(\.properties).map({ $0.name.uppercased() })
        where seen.insert(name).inserted && isMine({ $0.lines(name) }) {
            result.replace(name, with: mine.properties(name))
        }
        result.replace(
            "ATTENDEE",
            with: attendees(
                mine, onto: theirs, base: base, sent: sent, isNewTime: result.schedule != theirs.schedule))
        for name in Set(all.flatMap(\.components).map { $0.name.uppercased() })
        where mine.components(name) != theirs.components(name) && isMine({ $0.components(name) }) {
            result.components.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            result.components += mine.components(name)
        }

        guard !result.hasSameContent(as: theirs) else { return theirs }
        if mine.sequence > base.sequence {
            // Above both, or an attendee's client drops the update as older than what it has.
            let sequence = max(mine.sequence, theirs.sequence == base.sequence ? 0 : theirs.sequence + 1)
            result.setProperty("SEQUENCE", to: String(sequence))
        }
        for name in ["DTSTAMP", "LAST-MODIFIED"] {
            if let stamp = mine.property(name) { result.setProperty(name, to: stamp.rawValue) }
        }
        return result
    }

    /// Person by person, and for one person parameter by parameter, so somebody's answer and the
    /// role we gave them both stay.
    ///
    /// - Parameter isNewTime: the server gets another time than it has, so answers given until now
    ///   do not count (ADR-0172). When it has my time already, the answers there are to that time,
    ///   and my asking again is out of date.
    private static func attendees(
        _ mine: ICalComponent, onto theirs: ICalComponent, base: ICalComponent, sent: [ICalComponent],
        isNewTime: Bool
    ) -> [DirectoryProperty] {
        func people(_ component: ICalComponent) -> [String: DirectoryProperty] {
            Dictionary(
                component.properties("ATTENDEE").map { ($0.rawValue.lowercased(), $0) },
                uniquingKeysWith: { first, _ in first })
        }
        let (mineByAddress, theirsByAddress, baseByAddress) = (people(mine), people(theirs), people(base))
        let sentByAddress = sent.map(people)
        let organizer = theirs.property("ORGANIZER")?.rawValue.lowercased()

        var result: [DirectoryProperty] = theirs.properties("ATTENDEE").compactMap { person in
            let address = person.rawValue.lowercased()
            let before = baseByAddress[address]
            let ours = sentByAddress.compactMap { $0[address] }
            // Removed here. Somebody only they know stays.
            guard let mine = mineByAddress[address] else { return before == nil && ours.isEmpty ? person : nil }
            let asksAgain = mine.parameterValues("PARTSTAT").first?.uppercased() == "NEEDS-ACTION"
            var result = person
            for name in Set(
                ([mine, before].compactMap(\.self) + ours).flatMap(\.parameters).map { $0.name.uppercased() })
            {
                if name == "PARTSTAT", asksAgain { continue }
                let theirs = person.parameterValues(name)
                let isMine =
                    before.map { $0.parameterValues(name) != mine.parameterValues(name) } ?? false
                    || ours.contains { $0.parameterValues(name) == theirs }
                if isMine { result.take(name, from: mine) }
            }
            if isNewTime, address != organizer { result.take("PARTSTAT", from: mine) }
            return result
        }
        result += mine.properties("ATTENDEE").filter {
            let address = $0.rawValue.lowercased()
            return theirsByAddress[address] == nil && baseByAddress[address] == nil
        }
        return result
    }

    /// The server's envelope and zones around the merged parts, plus any zone only mine brings.
    private static func assemble(_ parts: [ICalComponent], theirs: ICalendar, mine: ICalendar) -> ICalendar {
        var result = theirs
        result.root.components.removeAll(where: \.isCalendarEntry)
        let zones = Set(theirs.timezones.compactMap { $0.property("TZID")?.rawValue })
        result.root.components += mine.timezones.filter { zone in
            zone.property("TZID").map { !zones.contains($0.rawValue) } ?? false
        }
        result.root.components += parts
        return result
    }
}

/// The events and tasks of one object by what they are about.
struct CalendarParts {
    struct Key: Hashable {
        var component: String
        var uid: String?
        /// The date it replaces, as a moment: one client writes it in UTC, another in local time.
        var slot: String?
    }

    private(set) var keys: [Key] = []
    private var byKey: [Key: ICalComponent] = [:]

    init(_ calendar: ICalendar) {
        for component in calendar.root.components where component.isCalendarEntry {
            let key = Self.key(of: component, in: calendar)
            if byKey.updateValue(component, forKey: key) == nil { keys.append(key) }
        }
    }

    subscript(key: Key) -> ICalComponent? { byKey[key] }

    static func key(of component: ICalComponent, in calendar: ICalendar) -> Key {
        Key(
            component: component.name.uppercased(), uid: component.property("UID")?.decodedValue(),
            slot: component.property("RECURRENCE-ID").map { slot(of: $0, in: calendar) })
    }

    private static func slot(of property: DirectoryProperty, in calendar: ICalendar) -> String {
        // Read as a start, which is the one time the format reader takes from outside.
        let start = DirectoryProperty(name: "DTSTART", parameters: property.parameters, value: property.rawValue)
        let time = ICalEvent(component: ICalComponent(name: "VEVENT", properties: [start])).start
        guard let time, !time.isDateOnly, let date = calendar.date(of: time, displayZone: .gmt) else {
            return property.rawValue
        }
        return String(Int64(date.timeIntervalSince1970))
    }
}

private typealias Parts = CalendarParts

extension ICalComponent {
    static let scheduleNames: Set<String> = ["DTSTART", "DTEND", "DURATION", "DUE", "RRULE", "RDATE", "EXDATE"]
    /// Rewritten by every client on every save, so a difference says nothing about intent.
    static let bookkeeping: Set<String> = ["DTSTAMP", "LAST-MODIFIED", "CREATED", "SEQUENCE"]

    var isCalendarEntry: Bool { ["VEVENT", "VTODO", "VJOURNAL"].contains(name.uppercased()) }

    var sequence: Int { property("SEQUENCE").flatMap { Int($0.rawValue) } ?? 0 }

    fileprivate func lines(_ name: String) -> [String] { properties(name).map(\.serializedLine) }

    fileprivate var schedule: [String: [String]] {
        Self.scheduleNames.reduce(into: [:]) { result, name in
            let lines = lines(name)
            if !lines.isEmpty { result[name] = lines }
        }
    }

    fileprivate func hasSameContent(as other: ICalComponent) -> Bool {
        func content(_ component: ICalComponent) -> [String] {
            component.properties.filter { !Self.bookkeeping.contains($0.name.uppercased()) }
                .map(\.serializedLine).sorted()
        }
        return content(self) == content(other) && components == other.components
    }

    /// Puts `replacements` where the first line of that name was, or at the end.
    fileprivate mutating func replace(_ name: String, with replacements: [DirectoryProperty]) {
        guard properties(name).map(\.serializedLine) != replacements.map(\.serializedLine) else { return }
        let place = properties.firstIndex { $0.isNamed(name) } ?? properties.endIndex
        removeProperties(name)
        properties.insert(contentsOf: replacements, at: min(place, properties.endIndex))
    }
}

extension DirectoryProperty {
    fileprivate mutating func take(_ name: String, from other: DirectoryProperty) {
        guard parameterValues(name) != other.parameterValues(name) else { return }
        parameters.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        parameters += other.parameters.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }
}
