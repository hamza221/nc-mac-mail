// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// When one component happens: its start and how long it lasts.
struct ICalTiming: Equatable {
    var form: ICalForm
    var start: Int
    /// `days` are calendar steps, `seconds` elapsed time. A `DTEND` gives an exact length and a
    /// `DURATION` a nominal one (RFC 5545 §3.8.5.3).
    var length: ICalDuration

    init?(_ component: ICalComponent, zones: ICalZones) {
        let isTodo = component.name.caseInsensitiveCompare("VTODO") == .orderedSame
        let due = isTodo ? component.property("DUE").map(ICalDateTime.init(property:)) : nil
        // A task with only a due date happens when it is due.
        guard let first = component.property("DTSTART").map(ICalDateTime.init(property:)) ?? due else { return nil }
        form = zones.form(of: first)
        guard let stamp = zones.stamp(of: first, in: form) else { return nil }
        start = stamp

        let end = isTodo ? due : component.property("DTEND").map(ICalDateTime.init(property:))
        if form.isDate {
            var days = 1
            if let end, let wall = end.wall {
                // DTEND is the day after the last one; a task is still due on its due date.
                days = CivilTime.floorDiv(wall - start, CivilTime.secondsPerDay) + (isTodo ? 1 : 0)
            } else if let duration = component.duration {
                days = duration.days + CivilTime.ceilDiv(duration.seconds, CivilTime.secondsPerDay)
            }
            length = ICalDuration(days: max(days, 1))
        } else if let end, let endStamp = zones.stamp(of: end, in: form) {
            length = ICalDuration(seconds: max(endStamp - start, 0))
        } else if let duration = component.duration, duration.days >= 0, duration.seconds >= 0 {
            length = duration
        } else {
            length = ICalDuration()
        }
    }

    func end(ofStart stamp: Int) -> Int { form.adding(length, to: stamp) }

    /// At least as long as the event can last in elapsed time, changes of offset included.
    var longest: Int {
        length.days * CivilTime.secondsPerDay + length.seconds + (length.days > 0 ? CivilTime.secondsPerDay : 0)
    }
}

extension ICalForm {
    func adding(_ duration: ICalDuration, to stamp: Int) -> Int {
        guard duration.days != 0 else { return stamp + duration.seconds }
        return self.stamp(ofWall: wall(stamp) + duration.days * CivilTime.secondsPerDay) + duration.seconds
    }
}

/// One `UID` of an object: the component that repeats, and the ones that replace single
/// occurrences of it. Stamps are in the domain of `form`: instants, or wall seconds.
struct ICalSeries {
    struct Override {
        var component: ICalComponent
        var timing: ICalTiming?
        /// The slot in the series it replaces.
        var slot: Int
        /// `RANGE=THISANDFUTURE`: it also moves and describes every later slot.
        var coversFuture: Bool
    }

    /// Nil when the object holds only overrides, which is what somebody invited to a single
    /// occurrence of a meeting receives.
    var master: ICalComponent?
    var timing: ICalTiming?
    var form: ICalForm
    var recurrence: ICalRecurrence?
    var overrides: [Override] = []
    var exceptions: Set<Int> = []
    /// `RDATE`s in order, with the end a `PERIOD` value brings along.
    var dates: [(start: Int, end: Int?)] = []
    let zones: ICalZones

    /// Every series of the object. A CalDAV object has one; an invitation may carry several.
    static func all(in calendar: ICalendar) -> [ICalSeries] {
        let zones = ICalZones(calendar)
        var order: [String] = []
        var groups: [String: [ICalComponent]] = [:]
        for component in calendar.root.components {
            let name = component.name.uppercased()
            guard name == "VEVENT" || name == "VTODO" else { continue }
            let key = name + (component.property("UID")?.rawValue ?? "")
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(component)
        }
        return order.compactMap { groups[$0] }.map { ICalSeries($0, zones: zones) }
    }

    init(_ components: [ICalComponent], zones: ICalZones) {
        self.zones = zones
        let master = components.first { $0.property("RECURRENCE-ID") == nil }
        self.master = master
        timing = master.flatMap { ICalTiming($0, zones: zones) }
        let replacements = components.filter { $0.property("RECURRENCE-ID") != nil }
        form =
            timing?.form ?? replacements.first?.property("RECURRENCE-ID").map {
                zones.form(of: ICalDateTime(property: $0))
            } ?? .utc

        for component in replacements {
            guard let property = component.property("RECURRENCE-ID"),
                let slot = zones.stamp(of: ICalDateTime(property: property), in: form)
            else { continue }
            let range = property.parameter("RANGE")?.values.first
            overrides.append(
                Override(
                    component: component,
                    timing: ICalTiming(component, zones: zones),
                    slot: slot,
                    coversFuture: range?.caseInsensitiveCompare("THISANDFUTURE") == .orderedSame))
        }
        overrides.sort { $0.slot < $1.slot }

        guard let master else { return }
        recurrence = master.recurrence
        for property in master.properties("EXDATE") {
            exceptions.formUnion(stamps(in: property).compactMap { $0?.start })
        }
        dates = master.properties("RDATE").flatMap { stamps(in: $0).compactMap(\.self) }.sorted { $0.start < $1.start }
    }

    /// The values of an `EXDATE` or `RDATE` line, in their order; nil for one that is no time.
    func stamps(in property: DirectoryProperty) -> [(start: Int, end: Int?)?] {
        let zone = property.parameter("TZID")?.values.first
        return property.rawValue.split(separator: ",").map { value in
            let period = value.split(separator: "/", maxSplits: 1).map(String.init)
            guard let first = period.first,
                let start = zones.stamp(of: ICalDateTime(raw: first, timeZoneID: zone), in: form)
            else { return nil }
            guard period.count == 2 else { return (start, nil) }
            let end =
                ICalDuration(period[1]).map { form.adding($0, to: start) }
                ?? zones.stamp(of: ICalDateTime(raw: period[1], timeZoneID: zone), in: form)
            return (start, end.map { max($0, start) })
        }
    }

    var rule: ICalRecurrenceRule? {
        if case .rule(let rule) = recurrence { rule } else { nil }
    }

    var isRecurring: Bool { recurrence != nil || !dates.isEmpty || !overrides.isEmpty }

    var isEndless: Bool { rule?.isEndless == true }

    // MARK: - Slots

    /// The slots of the series in order: `DTSTART`, the rule and the `RDATE`s, before anything
    /// is excluded or replaced.
    struct Slots {
        fileprivate var iterator: ICalRuleIterator?
        fileprivate var pending: Int?
        fileprivate var dates: ArraySlice<(start: Int, end: Int?)>

        var isExhausted: Bool { iterator?.isExhausted ?? false }

        mutating func next() -> (start: Int, end: Int?)? {
            if pending == nil { pending = iterator?.next() }
            if let date = dates.first, date.start <= pending ?? .max {
                // A slot named by both the rule and an RDATE happens once.
                dates = dates.drop { $0.start == date.start }
                if date.start == pending { pending = nil }
                return date
            }
            defer { pending = nil }
            return pending.map { ($0, nil) }
        }
    }

    /// `near` lets the walk begin just before that stamp when nothing earlier is of interest.
    func slots(near: Int? = nil) -> Slots {
        guard let timing else { return Slots(dates: []) }
        // No rule, or one we cannot expand: DTSTART alone.
        let rule = rule ?? ICalRecurrenceRule(frequency: .daily, count: 1)
        let until = rule.until.flatMap { time -> Int? in
            guard let parsed = CivilTime.parse(time.raw) else { return nil }
            // A date, or a time without a zone, is read in the series' own zone.
            return parsed.isUTC ? parsed.wall : form.stamp(ofWall: parsed.wall)
        }
        var iterator = ICalRuleIterator(rule: rule, start: timing.start, zone: form.zone, until: until)
        guard let near else { return Slots(iterator: iterator, dates: dates[...]) }
        iterator.skip(to: near)
        return Slots(iterator: iterator, dates: dates.drop { $0.start < near })
    }

    /// The first slot that was not deleted. An override does not take it away.
    var firstSlot: Int? {
        var slots = slots()
        while let slot = slots.next() {
            if !exceptions.contains(slot.start) { return slot.start }
        }
        return nil
    }

    func contains(slot wanted: Int) -> Bool {
        guard !exceptions.contains(wanted) else { return false }
        var slots = slots(near: wanted)
        while let slot = slots.next(), slot.start <= wanted {
            if slot.start == wanted { return true }
        }
        return false
    }

    // MARK: - What a slot shows

    struct Shown {
        var component: ICalComponent
        var form: ICalForm
        var start: Int
        var end: Int
    }

    /// The last `THISANDFUTURE` override at or before `slot`. The server ignores the range and
    /// moves one occurrence; the RFC and the web client move the rest too (ADR-0170).
    func governing(_ slot: Int) -> Override? {
        overrides.last { $0.coversFuture && $0.slot <= slot && $0.timing != nil }
    }

    func shown(slot: Int, end: Int?) -> Shown? {
        if let override = governing(slot), let own = override.timing {
            let shift = own.form.wall(own.start) - form.wall(override.slot)
            let start = own.form.stamp(ofWall: form.wall(slot) + shift)
            return Shown(component: override.component, form: own.form, start: start, end: own.end(ofStart: start))
        }
        guard let master, let timing else { return nil }
        return Shown(component: master, form: form, start: slot, end: end ?? timing.end(ofStart: slot))
    }

    static func shown(_ override: Override) -> Shown? {
        override.timing.map {
            Shown(component: override.component, form: $0.form, start: $0.start, end: $0.end(ofStart: $0.start))
        }
    }

    /// Slots an ordinary walk must leave out: deleted ones, and those an override stands for.
    var withheld: Set<Int> { exceptions.union(overrides.lazy.map(\.slot)) }

    /// How far a shown occurrence can lie from its slot, in seconds.
    var reach: Int {
        let longest = max(timing?.longest ?? 0, dates.map { ($0.end ?? $0.start) - $0.start }.max() ?? 0)
        let moved = overrides.filter(\.coversFuture).compactMap { override in
            override.timing.map { abs($0.start - override.slot) + $0.longest + 2 * CivilTime.secondsPerDay }
        }
        return max(longest, moved.max() ?? 0)
    }
}

extension ICalComponent {
    /// Two rules at once are something RFC 5545 advises against and nobody agrees on, so they
    /// count as one unsupported rule. Setting keeps the line's place; nil removes it.
    public var recurrence: ICalRecurrence? {
        get {
            let rules = properties("RRULE")
            guard let first = rules.first else { return nil }
            return rules.count == 1
                ? ICalRecurrence(first.rawValue) : .unsupported(rules.map(\.rawValue).joined(separator: " "))
        }
        set {
            guard newValue != recurrence else { return }
            if let newValue { setProperty("RRULE", to: newValue.rawValue) } else { removeProperties("RRULE") }
        }
    }

    var duration: ICalDuration? { property("DURATION").flatMap { ICalDuration($0.rawValue) } }
}
