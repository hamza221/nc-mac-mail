// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

/// How much of a series a change or a deletion is for.
public enum ICalScope: String, Sendable, CaseIterable, Codable {
    /// This occurrence. Also the only scope of an event that does not repeat.
    case occurrence
    /// This occurrence and every later one.
    case future
    case series
}

/// What has to be written to the server after an edit.
public enum ICalEdit: Sendable, Equatable {
    case updated(ICalendar)
    /// "This and future": the shortened series, and a new object with a new UID. Send `future`
    /// first, so an interruption duplicates and never loses (ADR-0144).
    case split(original: ICalendar, future: ICalendar)
    /// Nothing is left: delete the object.
    case deleted
}

public enum ICalEditError: Error, Sendable, Equatable {
    /// The series has no such occurrence, or no longer has it.
    case occurrenceNotFound
    /// `scopes(for:)` does not list this scope for this occurrence.
    case scopeNotOffered
}

/// Edits of one object. A CalDAV object holds one UID; if there are more, the first is edited.
extension ICalendar {
    /// The scopes to offer for an occurrence, for changing and for deleting it alike. These are
    /// the web client's: the first occurrence is the series, so it only offers the series; one
    /// that was already changed on its own only offers itself; an attendee's answer or deletion
    /// is for everything they were invited to; and a new repeat rule can only start here and
    /// apply onwards.
    public func scopes(
        for id: ICalRecurrenceID?, changingRule: Bool = false, asAttendee: Bool = false
    ) -> [ICalScope] {
        guard let series = ICalSeries.all(in: self).first else { return [] }
        guard series.isRecurring else { return [.occurrence] }
        guard let slot = id?.stamp else { return [] }
        if let override = series.override(at: slot) { return [override.coversFuture ? .future : .occurrence] }
        guard series.contains(slot: slot) else { return [] }
        if series.governing(slot) != nil { return [.occurrence] }
        if asAttendee || series.firstSlot == slot { return [.series] }
        // Ending a rule we cannot read would mean rewriting it.
        if case .unsupported = series.recurrence { return [.occurrence, .series] }
        return changingRule ? [.future] : ICalScope.allCases
    }

    /// The component an editor opens for an occurrence: the override, or the series' component
    /// with its times moved to this slot and its `COUNT` reduced to what remains from here.
    /// `id` may be nil for something that does not repeat, such as a task without dates.
    public func component(at id: ICalRecurrenceID?) -> ICalComponent? {
        guard let series = ICalSeries.all(in: self).first else { return nil }
        guard series.isRecurring else { return series.master }
        guard let slot = id?.stamp else { return nil }
        if let override = series.override(at: slot) { return override.component }
        return series.contains(slot: slot) ? series.fork(at: slot) : nil
    }

    /// The object with a component of its own for one date of the series, which says what the series
    /// says there: what an attendee answers when they answer for that date only. The same object
    /// when the date has one already, and nil when there is no such date.
    public func detaching(_ id: ICalRecurrenceID) -> ICalendar? {
        guard let series = ICalSeries.all(in: self).first, let slot = id.stamp else { return nil }
        if series.override(at: slot) != nil { return self }
        guard series.isRecurring, var component = component(at: id) else { return nil }
        for name in ["RRULE", "RDATE", "EXDATE"] { component.removeProperties(name) }
        component.insert(series.form.property("RECURRENCE-ID", slot), after: ["UID"])
        var result = self
        result.root.components.append(component)
        return result
    }

    /// Applies `edited`, a changed copy of `component(at: id)`.
    ///
    /// A series edit made from a later occurrence keeps the series' times and rule, as the web
    /// does: whoever renames the third meeting does not mean to start the series there. Lines
    /// nobody changed stay as they were, byte for byte.
    public func changing(
        _ id: ICalRecurrenceID?,
        to edited: ICalComponent,
        scope: ICalScope,
        newUID: String = UUID().uuidString.lowercased(),
        timestamp: Date = Date()
    ) throws(ICalEditError) -> ICalEdit {
        guard let series = ICalSeries.all(in: self).first, let before = component(at: id) else {
            throw .occurrenceNotFound
        }
        guard edited != before else { return .updated(self) }
        let ruleChanged = edited.lines("RRULE") != before.lines("RRULE")
        guard scopes(for: id, changingRule: ruleChanged).contains(scope) else { throw .scopeNotOffered }
        let change = Significance(from: before, to: edited)
        let now = ICalEvent.utcTimestamp(timestamp)
        var result = self

        guard series.isRecurring, let slot = id?.stamp else {
            var component = edited
            component.restore("UID", from: before)
            component.record(change, sequence: before.sequence, at: now)
            result.replace(before, with: component)
            return .updated(result)
        }
        if series.override(at: slot) != nil {
            var component = edited
            component.restore("UID", from: before)
            component.restore("RECURRENCE-ID", from: before)
            component.record(change, sequence: before.sequence, at: now)
            result.replace(before, with: component)
            return .updated(result)
        }
        guard let master = series.master else { throw .occurrenceNotFound }

        switch scope {
        case .occurrence:
            var component = edited
            for name in ["RRULE", "RDATE", "EXDATE", "RECURRENCE-ID"] { component.removeProperties(name) }
            component.restore("UID", from: master)
            let place = component.properties.firstIndex { $0.isNamed("DTSTART") || $0.isNamed("DUE") } ?? 0
            component.properties.insert(series.form.property("RECURRENCE-ID", slot), at: place)
            // Continues the series' SEQUENCE: an attendee's client drops an update numbered
            // below the invitation it already has (RFC 5546 §2.1.4).
            component.record(change, sequence: before.sequence, at: now)
            result.root.components.append(component)
            return .updated(result)

        case .series where series.firstSlot == slot:
            var component = edited
            component.restore("UID", from: master)
            if change.isTiming {
                series.moveSchedule(of: &component, from: slot, before: before)
                // A new length or rule leaves every slot where it was.
                if let moved = ICalTiming(component, zones: series.zones),
                    moved.start != slot || moved.form != series.form
                {
                    result.moveOverrides(of: series, from: slot, to: moved)
                }
            } else {
                // With its real first occurrence deleted, the series starts before `slot`.
                for name in ["DTSTART", "DTEND", "DUE", "RRULE"] { component.restore(name, from: master) }
            }
            if component.recurrence == nil, series.recurrence != nil {
                // Somebody who ends the repetition wants one event, not one and the dates that had
                // been changed.
                for name in ["EXDATE", "RDATE"] { component.removeProperties(name) }
                for override in series.overrides { result.replace(override.component, with: nil) }
            }
            component.record(change, sequence: master.sequence, at: now)
            result.replace(master, with: component)
            return .updated(result)

        case .series:
            var component = master
            component.adopt(edited, changedFrom: before)
            let textual = Significance(from: master, to: component)
            guard component != master else { return .updated(self) }
            component.record(textual, sequence: master.sequence, at: now)
            result.replace(master, with: component)
            return .updated(result)

        case .future:
            var component = edited
            component.setProperty("UID", to: ContentLine.escape(newUID))
            // Deleted later dates stay deleted, which the web forgets (ADR-0171).
            series.filterValues(of: "EXDATE", in: &component) { $0 > slot }
            series.filterValues(of: "RDATE", in: &component) { $0 > slot }
            series.moveSchedule(of: &component, from: slot, before: before)
            if component.recurrence == nil, before.recurrence != nil {
                for name in ["EXDATE", "RDATE"] { component.removeProperties(name) }
            }
            component.addProperty(Self.sibling(of: master))
            for name in ["CREATED", "DTSTAMP", "LAST-MODIFIED"] { component.setProperty(name, to: now) }
            component.setProperty("SEQUENCE", to: "0")
            // A new UID is a new invitation to everybody.
            component.resetAnswers(requestingReply: true)
            var future = ICalendar()
            future.root.components = timezones + [component]

            result = shortened(series, before: slot, at: now, sibling: component)
            return .split(original: result, future: future)
        }
    }

    /// The scopes to offer for giving an occurrence another time, `edited` being what
    /// ``retimed(_:start:end:isAllDay:displayZone:)`` made of it. Those of
    /// ``scopes(for:changingRule:asAttendee:)`` without the ones the rest of the series cannot follow:
    /// a rule like "the first working day", or dates listed one by one. Empty when nothing is left.
    public func scopes(forMoving id: ICalRecurrenceID?, to edited: ICalComponent) -> [ICalScope] {
        let offered = scopes(for: id)
        guard let series = ICalSeries.all(in: self).first, series.isRecurring, let slot = id?.stamp,
            series.override(at: slot) == nil
        else { return offered }
        guard let target = ICalTiming(edited, zones: series.zones), target.form.isDate == series.form.isDate else {
            return []
        }
        return series.canFollow(from: slot, to: target) ? offered : offered.filter { $0 == .occurrence }
    }

    /// Applies `edited`, a copy of `component(at: id)` with other times and nothing else changed.
    ///
    /// Unlike ``changing(_:to:scope:newUID:timestamp:)``, `.series` moves every occurrence by as much
    /// as this one was moved, and the rule goes along: whoever drags a Monday meeting to Tuesday and
    /// says "all events" wants them all on Tuesday (ADR-0205).
    public func moving(
        _ id: ICalRecurrenceID?,
        to edited: ICalComponent,
        scope: ICalScope,
        newUID: String = UUID().uuidString.lowercased(),
        timestamp: Date = Date()
    ) throws(ICalEditError) -> ICalEdit {
        guard scopes(forMoving: id, to: edited).contains(scope) else { throw .scopeNotOffered }
        guard scope != .occurrence, let series = ICalSeries.all(in: self).first, let slot = id?.stamp,
            series.override(at: slot) == nil, let master = series.master, let timing = series.timing,
            let target = ICalTiming(edited, zones: series.zones), edited != component(at: id)
        else { return try changing(id, to: edited, scope: scope, newUID: newUID, timestamp: timestamp) }
        let rule = series.rule(from: slot, to: target)

        if scope == .future {
            let edit = try changing(id, to: edited, scope: scope, newUID: newUID, timestamp: timestamp)
            guard case .split(let original, var future) = edit else { return edit }
            for index in future.root.components.indices { future.root.components[index].takeDays(of: rule) }
            return .split(original: original, future: future)
        }

        var component = master
        let start = series.moved(timing.start, from: slot, to: target)
        component.setTiming(start: start, end: target.end(ofStart: start), form: target.form, zones: series.zones)
        series.moveSchedule(of: &component, from: timing.start, before: master)
        component.takeDays(of: rule)
        var result = self
        if let moved = ICalTiming(component, zones: series.zones), moved.start != timing.start {
            result.moveOverrides(of: series, from: timing.start, to: moved)
        }
        component.record(
            Significance(from: master, to: component), sequence: master.sequence, at: ICalEvent.utcTimestamp(timestamp))
        result.replace(master, with: component)
        return .updated(result)
    }

    /// Removes an occurrence, it and all later ones, or everything.
    public func deleting(
        _ id: ICalRecurrenceID?, scope: ICalScope, timestamp: Date = Date()
    ) throws(ICalEditError) -> ICalEdit {
        guard let series = ICalSeries.all(in: self).first else { throw .occurrenceNotFound }
        // Deleting everything has no wrong starting point.
        if scope == .series || !series.isRecurring { return .deleted }
        guard let slot = id?.stamp, component(at: id) != nil else { throw .occurrenceNotFound }
        guard scopes(for: id).contains(scope) else { throw .scopeNotOffered }
        let now = ICalEvent.utcTimestamp(timestamp)

        var result = self
        if scope == .future {
            result = shortened(series, before: slot, at: now, sibling: nil)
        } else {
            if let override = series.override(at: slot) { result.replace(override.component, with: nil) }
            if let master = series.master {
                var component = master
                component.insert(series.form.property("EXDATE", slot), after: ["EXDATE", "RDATE", "RRULE", "DTSTART"])
                component.record(Significance(isTextual: true), sequence: master.sequence, at: now)
                result.replace(master, with: component)
            }
        }
        guard let left = ICalSeries.all(in: result).first, !left.overrides.isEmpty || left.firstSlot != nil else {
            return .deleted
        }
        return .updated(result)
    }

    // MARK: - Pieces

    /// The object with nothing at or after `slot` in it.
    private func shortened(
        _ series: ICalSeries, before slot: Int, at now: String, sibling: ICalComponent?
    ) -> ICalendar {
        var result = self
        for override in series.overrides where override.slot >= slot {
            result.replace(override.component, with: nil)
        }
        guard let master = series.master else { return result }
        var component = master
        if series.rule != nil {
            component.endRule(until: series.form.untilText(just: slot))
        }
        series.filterValues(of: "EXDATE", in: &component) { $0 < slot }
        series.filterValues(of: "RDATE", in: &component) { $0 < slot }
        if let sibling { component.addProperty(Self.sibling(of: sibling)) }
        component.record(Significance(isTextual: true), sequence: master.sequence, at: now)
        result.replace(master, with: component)
        return result
    }

    private static func sibling(of component: ICalComponent) -> DirectoryProperty {
        DirectoryProperty(
            name: "RELATED-TO",
            parameters: [DirectoryParameter(name: "RELTYPE", values: ["SIBLING"])],
            value: component.property("UID")?.rawValue ?? "")
    }

    private mutating func replace(_ old: ICalComponent, with new: ICalComponent?) {
        guard let index = root.components.firstIndex(of: old) else { return }
        if let new { root.components[index] = new } else { root.components.remove(at: index) }
    }

    /// Overrides name their slot by its time, so they follow the series when it moves. One made
    /// for an `RDATE` stays: explicit dates do not move with the rule.
    private mutating func moveOverrides(of series: ICalSeries, from slot: Int, to moved: ICalTiming) {
        for override in series.overrides where !series.isExplicitDate(override.slot, movingTo: moved.form) {
            var component = override.component
            var property = moved.form.property(
                "RECURRENCE-ID", series.moved(override.slot, from: slot, to: moved))
            if let range = component.property("RECURRENCE-ID")?.parameter("RANGE") { property.parameters.append(range) }
            component.replaceProperties("RECURRENCE-ID", with: [property])
            replace(override.component, with: component)
        }
    }
}

/// What a change means for the people invited (ADR-0172).
private struct Significance {
    /// Raises `SEQUENCE`: the web client's and the server's list.
    var isTextual = false
    /// Also asks everybody again: RFC 6638 §3.2.8. Nobody has agreed to the new time yet, while
    /// a corrected typo in the description does not undo an answer.
    var isTiming = false

    init(isTextual: Bool) { self.isTextual = isTextual }

    init(from old: ICalComponent, to new: ICalComponent) {
        func differs(_ names: [String]) -> Bool { names.contains { old.lines($0) != new.lines($0) } }
        isTiming = differs(["DTSTART", "DTEND", "DURATION", "DUE", "RRULE", "RDATE", "EXDATE"])
        isTextual = isTiming || differs(["STATUS", "SUMMARY", "LOCATION", "DESCRIPTION"])
    }
}

extension ICalSeries {
    fileprivate func override(at slot: Int) -> Override? { overrides.first { $0.slot == slot } }

    /// The component that describes `slot`, moved there.
    fileprivate func fork(at slot: Int) -> ICalComponent? {
        let explicitEnd = dates.first { $0.start == slot }?.end
        guard let shown = shown(slot: slot, end: explicitEnd) else { return nil }
        var component = shown.component
        component.removeProperties("RECURRENCE-ID")
        if slot == timing?.start && governing(slot) == nil && explicitEnd == nil { return component }

        if let count = rule?.count, governing(slot) == nil {
            component.endRule(count: remaining(count, from: slot))
        }
        component.setTime("DTSTART", to: shown.start, in: shown.form)
        if explicitEnd != nil {
            component.removeProperties("DURATION")
            component.replaceProperties("DTEND", with: [shown.form.property("DTEND", shown.end)])
        }
        for name in ["DTEND", "DUE"] {
            guard let property = component.property(name) else { continue }
            let form = zones.form(of: ICalDateTime(property: property))
            // A task is due on its last day, not on the day after it.
            let end = shown.end - (name == "DUE" && shown.form.isDate ? CivilTime.secondsPerDay : 0)
            component.setTime(
                name, to: form.isInstant == shown.form.isInstant ? end : form.stamp(ofWall: shown.form.wall(end)),
                in: form)
        }
        return component
    }

    /// How many starts the rule still makes from `slot` on. A start that is only an `RDATE` is
    /// one more, because `DTSTART` counts wherever it comes from.
    private func remaining(_ count: Int, from slot: Int) -> Int {
        guard let rule, let timing else { return count }
        var iterator = ICalRuleIterator(rule: rule, start: timing.start, zone: form.zone, until: nil)
        var before = 0
        while let start = iterator.next() {
            if start == slot { return count - before }
            if start > slot { break }
            before += 1
        }
        return count - before + 1
    }

    // MARK: - Moving a schedule

    /// The rule after the occurrence at `slot` moved to `target`; nil without one, or when it cannot
    /// follow.
    fileprivate func rule(from slot: Int, to target: ICalTiming) -> ICalRecurrenceRule? {
        rule?.following(
            from: form.wall(slot), to: target.form.wall(target.start),
            hasExceptions: !exceptions.isEmpty || !overrides.isEmpty)
    }

    /// Whether the other occurrences can move by as much as this one.
    fileprivate func canFollow(from slot: Int, to target: ICalTiming) -> Bool {
        // Dates listed one by one stay where they are, and a rule nobody can read is not rewritten.
        guard dates.isEmpty else { return false }
        return recurrence == nil || rule(from: slot, to: target) != nil
    }

    /// The slot `stamp` becomes when the occurrence at `slot` moves to `timing`: the same
    /// distance on the clock, so a move across a time change does not shear the series.
    fileprivate func moved(_ stamp: Int, from slot: Int, to timing: ICalTiming) -> Int {
        let distance = timing.form.wall(timing.start) - form.wall(slot)
        return timing.form.stamp(ofWall: form.wall(stamp) + distance)
    }

    fileprivate func isExplicitDate(_ stamp: Int, movingTo form: ICalForm) -> Bool {
        form.isDate == self.form.isDate && dates.contains { $0.start == stamp }
    }

    /// Moves the parts of a schedule that are written as absolute times, `EXDATE` and `UNTIL`,
    /// along with an edited start. Parts the user edited are taken as they are.
    fileprivate func moveSchedule(of component: inout ICalComponent, from slot: Int, before: ICalComponent) {
        guard let timing = ICalTiming(component, zones: zones), timing.start != slot || timing.form != form else {
            return
        }
        for name in ["EXDATE", "RDATE"] {
            // An RDATE keeps its time, but has to stay the same kind of value as DTSTART.
            if name == "RDATE" && timing.form.isDate == form.isDate { continue }
            for index in component.properties.indices where component.properties[index].isNamed(name) {
                let values = stamps(in: component.properties[index]).compactMap { $0?.start }
                guard let first = values.first else { continue }
                let targets = values.map {
                    isExplicitDate($0, movingTo: timing.form) ? $0 : moved($0, from: slot, to: timing)
                }
                var property = timing.form.property(name, targets.first ?? first)
                // One line has one zone; a time that cannot be written in it turns the line to UTC.
                let texts = targets.map { timing.form.property(name, $0) }
                if texts.allSatisfy({ $0.parameters == property.parameters }) {
                    property.rawValue = texts.map(\.rawValue).joined(separator: ",")
                } else {
                    property = DirectoryProperty(
                        name: name, value: targets.map(ICalForm.utc.text).joined(separator: ","))
                }
                component.properties[index] = property
            }
        }
        if component.lines("RRULE") == before.lines("RRULE"), let raw = rule?.until?.raw,
            let until = CivilTime.parse(raw)
        {
            let last = until.isUTC ? until.wall : form.stamp(ofWall: until.wall)
            component.endRule(until: timing.form.untilText(moved(last, from: slot, to: timing)))
        }
    }

    /// Drops the dates of a list that fail `keep`. A line that keeps all of them is not touched.
    fileprivate func filterValues(of name: String, in component: inout ICalComponent, _ keep: (Int) -> Bool) {
        for index in component.properties.indices.reversed() where component.properties[index].isNamed(name) {
            let tokens = component.properties[index].rawValue.split(separator: ",")
            let kept = zip(tokens, stamps(in: component.properties[index]))
                .filter { $0.1.map { keep($0.start) } ?? true }.map(\.0)
            if kept.isEmpty {
                component.properties.remove(at: index)
            } else if kept.count < tokens.count {
                component.properties[index].rawValue = kept.joined(separator: ",")
            }
        }
    }
}

extension ICalForm {
    /// `UNTIL` as RFC 5545 wants it: a date for all-day, local for floating, UTC for the rest.
    fileprivate func untilText(_ stamp: Int) -> String { isInstant ? ICalForm.utc.text(stamp) : text(stamp) }

    /// The `UNTIL` of a series that stops before `slot`.
    fileprivate func untilText(just slot: Int) -> String { untilText(slot - 1) }
}

extension ICalComponent {
    fileprivate func lines(_ name: String) -> [String] { properties(name).map(\.serializedLine) }

    fileprivate var sequence: Int { property("SEQUENCE").flatMap { Int($0.rawValue) } ?? 0 }

    fileprivate mutating func record(_ change: Significance, sequence: Int, at now: String) {
        if change.isTiming { resetAnswers(requestingReply: false) }
        if change.isTextual { setProperty("SEQUENCE", to: String(sequence + 1)) }
        setProperty("DTSTAMP", to: now)
        setProperty("LAST-MODIFIED", to: now)
    }

    /// Everybody but the organiser has to answer again. Without an organiser nobody was invited.
    mutating func resetAnswers(requestingReply: Bool) {
        guard let organizer = property("ORGANIZER")?.rawValue.lowercased() else { return }
        for index in properties.indices
        where properties[index].isNamed("ATTENDEE") && properties[index].rawValue.lowercased() != organizer {
            let attendee = ICalAttendee(property: properties[index])
            // Absent means NEEDS-ACTION already, so the line can stay as it is.
            if let partstat = attendee.partstat, partstat != .needsAction {
                properties[index].setParameter("PARTSTAT", to: ICalPartstat.needsAction.rawValue)
            }
            if requestingReply && !attendee.rsvp { properties[index].setParameter("RSVP", to: "TRUE") }
        }
    }

    /// Takes over what the user changed, except everything that says when the series happens.
    fileprivate mutating func adopt(_ edited: ICalComponent, changedFrom before: ICalComponent) {
        let own: Set = [
            "UID", "RECURRENCE-ID", "DTSTART", "DTEND", "DURATION", "DUE", "RRULE", "RDATE", "EXDATE",
            "SEQUENCE", "DTSTAMP", "CREATED", "LAST-MODIFIED",
        ]
        var seen: Set<String> = []
        for name in (edited.properties + before.properties).map({ $0.name.uppercased() })
        where !own.contains(name) && seen.insert(name).inserted && edited.lines(name) != before.lines(name) {
            replaceProperties(name, with: edited.properties(name))
        }
        if edited.components("VALARM") != before.components("VALARM") {
            replaceComponents("VALARM", with: edited.components("VALARM"))
        }
    }

    fileprivate mutating func restore(_ name: String, from other: ICalComponent) {
        if lines(name) != other.lines(name) { replaceProperties(name, with: other.properties(name)) }
    }

    /// Puts `replacements` where the first line of that name was, or at the end.
    fileprivate mutating func replaceProperties(_ name: String, with replacements: [DirectoryProperty]) {
        let place = properties.firstIndex { $0.isNamed(name) }
        removeProperties(name)
        properties.insert(contentsOf: replacements, at: place ?? properties.endIndex)
    }

    mutating func replaceComponents(_ name: String, with replacements: [ICalComponent]) {
        func matches(_ component: ICalComponent) -> Bool {
            component.name.caseInsensitiveCompare(name) == .orderedSame
        }
        let place = components.firstIndex(where: matches)
        components.removeAll(where: matches)
        components.insert(contentsOf: replacements, at: place ?? components.endIndex)
    }

    fileprivate mutating func insert(_ property: DirectoryProperty, after names: [String]) {
        for name in names {
            if let index = properties.lastIndex(where: { $0.isNamed(name) }) {
                properties.insert(property, at: index + 1)
                return
            }
        }
        properties.append(property)
    }

    /// Which days a moved rule names. Its end is the engine's to move, and stays as it is here.
    fileprivate mutating func takeDays(of rule: ICalRecurrenceRule?) {
        guard let rule, case .rule(var own) = recurrence else { return }
        (own.days, own.monthDays, own.months, own.weekStart) = (
            rule.days, rule.monthDays, rule.months, rule.weekStart
        )
        recurrence = .rule(own)
    }

    /// Rewrites one time and keeps the line's other parameters.
    fileprivate mutating func setTime(_ name: String, to stamp: Int, in form: ICalForm) {
        guard let index = properties.firstIndex(where: { $0.isNamed(name) }) else { return }
        let replacement = form.property(name, stamp)
        if replacement.parameter("TZID") == properties[index].parameter("TZID") {
            properties[index].rawValue = replacement.rawValue
        } else {
            properties[index] = replacement
        }
    }

    /// Gives the rule another end and leaves its other parts as another client wrote them.
    fileprivate mutating func endRule(count: Int? = nil, until: String? = nil) {
        guard let index = properties.firstIndex(where: { $0.isNamed("RRULE") }) else { return }
        var parts = properties[index].rawValue.split(separator: ";").map(String.init)
        func isEnd(_ part: String) -> Bool {
            let name = part.prefix { $0 != "=" }.uppercased()
            return name == "COUNT" || name == "UNTIL"
        }
        let place = parts.firstIndex(where: isEnd) ?? parts.endIndex
        parts.removeAll(where: isEnd)
        parts.insert(count.map { "COUNT=\($0)" } ?? until.map { "UNTIL=" + $0 } ?? "", at: place)
        let value = parts.joined(separator: ";")
        if value != properties[index].rawValue { properties[index].rawValue = value }
    }
}

extension DirectoryProperty {
    fileprivate mutating func setParameter(_ name: String, to value: String) {
        let parameter = DirectoryParameter(name: name, values: [value])
        if let index = parameters.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            parameters[index] = parameter
        } else {
            parameters.append(parameter)
        }
    }
}
