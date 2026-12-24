// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

/// Names one occurrence of a series, whatever happened to it since: the slot it was made for,
/// in one canonical spelling, so it can be stored, compared and sent through a queue.
/// `20270113T090000Z` for a time in any zone, `20270113` for a day, `20270113T100000` for a
/// floating time.
public struct ICalRecurrenceID: RawRepresentable, Sendable, Hashable, Codable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(stamp: Int, form: ICalForm) {
        rawValue = form.isInstant ? ICalForm.utc.text(stamp) : form.text(stamp)
    }

    var stamp: Int? { CivilTime.parse(rawValue)?.wall }
}

/// One time an event or task happens.
public struct ICalOccurrence: Sendable, Equatable {
    public let recurrenceID: ICalRecurrenceID
    /// The component that describes it: the series, or the override that replaces this slot. Its
    /// `DTSTART` is the series' first one; `ICalendar.component(at:)` moves it here for editing.
    public let component: ICalComponent
    public let start: Date
    /// Exclusive. For an all-day occurrence, midnight after its last day.
    public let end: Date
    public let isAllDay: Bool
    /// True when `component` is an override of this slot.
    public let isOverride: Bool
    public let isRecurring: Bool

    let shownStart: Int
    let shownEnd: Int
    let form: ICalForm
    let displayZone: ICalZone
}

/// The occurrences of an object in a range, and whether they are all of them.
public struct ICalExpansion: Sendable, Equatable {
    /// By start, then by slot.
    public var occurrences: [ICalOccurrence] = []
    /// The rule asked for more than the limit, or for more work than a view may cost.
    public var isTruncated = false
    /// A rule we cannot expand. Its first occurrence is in `occurrences`; the interface says that
    /// the event repeats in a way this app cannot show.
    public var unsupportedRule: String?
}

/// The range an object covers over all its occurrences, for the store's columns. Floating and
/// all-day times have no instant, so theirs are given as if in UTC, and a query has to widen its
/// range by a day on each side (ADR-0142).
public struct ICalBounds: Sendable, Equatable {
    public var firstStart: Date
    /// Nil only for a series without an end, or one with more occurrences than are worth
    /// counting: treat both as endless. A single event always has its end here, equal to its
    /// start when it has no length.
    public var lastEnd: Date?
}

extension ICalendar {
    /// The occurrences that overlap `range`, for events and tasks, at most `limit` of them.
    ///
    /// Floating and all-day times are placed on the clock of `displayZone`. A task without any
    /// date has no occurrence. The work is bounded as well as the result, so a rule that repeats
    /// every second, or never matches, returns quickly and says it was cut short.
    public func occurrences(in range: Range<Date>, displayZone: TimeZone, limit: Int = 5_000) -> ICalExpansion {
        let lower = CivilTime.seconds(range.lowerBound)
        let upper = CivilTime.seconds(range.upperBound, rounding: .up)
        let zone = ICalZone.system(displayZone)
        var result = ICalExpansion()
        for series in ICalSeries.all(in: self) {
            if case .unsupported(let raw) = series.recurrence { result.unsupportedRule = raw }
            series.expand(lower: lower, upper: upper, displayZone: zone, limit: limit, into: &result)
        }
        result.occurrences.sort {
            $0.start != $1.start ? $0.start < $1.start : $0.recurrenceID.rawValue < $1.recurrenceID.rawValue
        }
        return result
    }

    /// The date a component of this object stands for, in the spelling occurrences are named by. Nil
    /// for the series itself and for an event that does not repeat.
    public func recurrenceID(of component: ICalComponent) -> ICalRecurrenceID? {
        for series in ICalSeries.all(in: self) {
            if let date = series.overrides.first(where: { $0.component == component }) {
                return ICalRecurrenceID(stamp: date.slot, form: series.form)
            }
        }
        return nil
    }

    /// Nil when nothing in the object ever happens: a task without dates, or a series whose
    /// every occurrence was deleted.
    public func bounds() -> ICalBounds? {
        var first: Int?
        var last: Int?
        var isEndless = false
        for bounds in ICalSeries.all(in: self).compactMap({ $0.bounds() }) {
            first = min(first ?? bounds.first, bounds.first)
            last = bounds.last.map { max(last ?? $0, $0) } ?? last
            isEndless = isEndless || bounds.last == nil
        }
        guard let first else { return nil }
        func date(_ seconds: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(seconds)) }
        return ICalBounds(firstStart: date(first), lastEnd: isEndless ? nil : last.map(date))
    }
}

extension ICalSeries {
    fileprivate func expand(
        lower: Int, upper: Int, displayZone: ICalZone, limit: Int, into result: inout ICalExpansion
    ) {
        /// False once the limit is reached.
        func add(_ shown: Shown, slot: Int, isOverride: Bool) -> Bool {
            let zone = shown.form.isInstant ? ICalZone.utc : displayZone
            let start = zone.instant(ofWall: shown.start)
            let end = zone.instant(ofWall: shown.end)
            // An event without length belongs to the range it starts in (RFC 4791 §9.9);
            // otherwise a midnight reminder would fall between two days.
            guard start < upper, end > lower || (start == end && start >= lower) else { return true }
            guard result.occurrences.count < limit else {
                result.isTruncated = true
                return false
            }
            result.occurrences.append(
                ICalOccurrence(
                    recurrenceID: ICalRecurrenceID(stamp: slot, form: form),
                    component: shown.component,
                    start: Date(timeIntervalSince1970: TimeInterval(start)),
                    end: Date(timeIntervalSince1970: TimeInterval(end)),
                    isAllDay: shown.form.isDate,
                    isOverride: isOverride,
                    isRecurring: isRecurring,
                    shownStart: shown.start,
                    shownEnd: shown.end,
                    form: shown.form,
                    displayZone: displayZone))
            return true
        }

        // An override may have been moved anywhere, so all of them are looked at.
        for override in overrides {
            guard let shown = Self.shown(override) else { continue }
            guard add(shown, slot: override.slot, isOverride: true) else { return }
        }
        // A wall clock can be most of a day away from UTC.
        let slack = reach + (form.isInstant ? 0 : CivilTime.secondsPerDay)
        let withheld = withheld
        var slots = slots(near: lower - slack)
        while let slot = slots.next(), slot.start < upper + slack {
            guard !withheld.contains(slot.start), let shown = shown(slot: slot.start, end: slot.end) else { continue }
            guard add(shown, slot: slot.start, isOverride: false) else { return }
        }
        if slots.isExhausted { result.isTruncated = true }
    }

    /// `last` is nil for a series without an end.
    fileprivate func bounds() -> (first: Int, last: Int?)? {
        var first: Int?
        var last: Int?
        func include(_ shown: Shown) {
            first = min(first ?? shown.start, shown.start)
            last = max(last ?? shown.end, shown.end)
        }
        overrides.compactMap(Self.shown).forEach(include)
        let withheld = withheld
        var slots = slots()
        while let slot = slots.next() {
            guard !withheld.contains(slot.start), let shown = shown(slot: slot.start, end: slot.end) else { continue }
            include(shown)
            if isEndless { break }
        }
        guard let first else { return nil }
        // Too long to walk to its end: an object that is a candidate for every range is slower
        // to query, one with a wrong end would be missing from the calendar.
        return (first, isEndless || slots.isExhausted ? nil : last)
    }
}
