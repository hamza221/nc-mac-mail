// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore

/// What should ring, worked out from the mirror at one moment.
nonisolated struct ReminderPlan: Equatable, Sendable {
    /// Still to come, the earliest first, never more than ``ReminderPlanner/limit`` with the snoozed.
    var upcoming: [EventReminder] = []
    /// Reminders the user snoozed whose event is still there, at the same time. Their text is new.
    var snoozed: [EventReminder] = []
    /// Moments that passed in the last two days. A Mac that wakes up plans before macOS shows what
    /// it slept through, and must not take that away.
    var due: Set<String> = []
    /// Whether every reminder of the window is in ``upcoming``.
    var isComplete = true

    /// What has to change for the notification centre to hold this plan.
    func changes(from pending: [EventReminder], now: Date) -> (remove: [String], add: [EventReminder]) {
        let held = Dictionary(pending.map { ($0.identifier, $0) }) { first, _ in first }
        let wanted = Dictionary((upcoming + snoozed).map { ($0.identifier, $0) }) { first, _ in first }
        return (
            held.keys.filter { wanted[$0] == nil && !due.contains($0) }.sorted(),
            wanted.values.filter { $0.fireDate > now && held[$0.identifier] != $0 }
                .sorted { ($0.fireDate, $0.identifier) < ($1.fireDate, $1.identifier) }
        )
    }
}

/// Turns objects with alarms into a ``ReminderPlan``
/// ([ADR-0220](../../../docs/decisions/0220-reminders-ring-for-whom-the-server-rings.md)).
///
/// Pure, so that a test says what time it is, and where.
nonisolated struct ReminderPlanner: Sendable {
    struct Login: Sendable {
        /// The user's own, lowercased.
        var addresses: Set<String> = []
        var host: String?
        var accounts: [EventReminder.LateReply.Account] = []
    }

    static let window: TimeInterval = 48 * 3_600
    /// The most macOS is asked to hold. A busy two days have about twenty.
    static let limit = 64
    /// An alarm can be this long before its event, and this long after.
    static let farthestBefore: TimeInterval = 366 * 86_400
    static let farthestAfter: TimeInterval = 31 * 86_400

    /// The objects that can have an alarm in the window at `now`, as the store takes it.
    static func range(at now: Date) -> Range<Int64> {
        // The extra day is for all-day and floating times, which the store keeps as if in UTC.
        let lower = now.addingTimeInterval(-window - farthestAfter - 86_400)
        let upper = now.addingTimeInterval(window + farthestBefore + 86_400)
        return Int64(lower.timeIntervalSince1970)..<Int64(upper.timeIntervalSince1970)
    }

    let now: Date
    /// Its time zone is where all-day and floating times are.
    let calendar: Calendar
    let locale: Locale
    /// The hosts of all logins: a room on one server can be in the calendar of another.
    let logins: [Int64: Login]

    /// - Parameter snoozed: what the user snoozed and has not been shown yet.
    func plan(_ candidates: [CalendarReminderCandidate], snoozed: [EventReminder] = []) -> ReminderPlan {
        let snoozes = Dictionary(grouping: snoozed, by: \.occurrence.objectId)
        var rings: [Ring: EventReminder] = [:]
        var plan = ReminderPlan()
        for candidate in candidates {
            // Rows stay after a sign-out that keeps the local copy.
            guard let login = logins[candidate.loginId] else { continue }
            collect(
                candidate, login: login, snoozed: snoozes[candidate.object.id] ?? [], rings: &rings, plan: &plan)
        }
        let all = rings.values.sorted {
            ($0.fireDate, $0.title, $0.identifier) < ($1.fireDate, $1.title, $1.identifier)
        }
        plan.due = Set(all.lazy.filter { $0.fireDate <= now }.map(\.identifier))
        let coming = all.filter { $0.fireDate > now }
        plan.upcoming = Array(coming.prefix(max(0, Self.limit - plan.snoozed.count)))
        plan.isComplete = plan.upcoming.count == coming.count
        return plan
    }

    /// What makes two reminders one: the same event at the same moment, in two calendars or from
    /// two alarms.
    private struct Ring: Hashable {
        let event: String
        /// Nil for an alarm at a fixed date, which every occurrence of a series repeats.
        let recurrenceID: String?
        let date: Date
    }

    private func collect(
        _ candidate: CalendarReminderCandidate, login: Login, snoozed: [EventReminder],
        rings: inout [Ring: EventReminder], plan: inout ReminderPlan
    ) {
        let object = candidate.object
        guard let parsed = try? ICalendar.parse(object.ics) else { return }
        let alarms = parsed.root.components.flatMap(\.alarms).filter(\.ringsHere)
        guard !alarms.isEmpty else { return }
        var lower = now.addingTimeInterval(-Self.window - 86_400 - alarms.map(\.longestAfter).reduce(0, max))
        let upper = now.addingTimeInterval(Self.window + 86_400 + alarms.map(\.longestBefore).reduce(0, max))
        for reminder in snoozed { lower = min(lower, reminder.occurrence.start.addingTimeInterval(-1)) }

        let window = now.addingTimeInterval(-Self.window)...now.addingTimeInterval(Self.window)
        for occurrence in parsed.occurrences(in: lower..<upper, displayZone: calendar.timeZone).occurrences {
            let times = occurrence.alarmTimes.filter { $0.alarm.ringsHere && window.contains($0.date) }
            let waiting = snoozed.filter {
                $0.occurrence.recurrenceID == occurrence.recurrenceID.rawValue
                    && $0.occurrence.start == occurrence.start
            }
            guard !times.isEmpty || !waiting.isEmpty, let template = template(occurrence, of: candidate, login: login)
            else { continue }
            for reminder in waiting {
                plan.snoozed.append(at(reminder.fireDate, template, occurrence).snoozed(until: reminder.fireDate))
            }
            for time in times {
                var isFixed = false
                if case .at = time.alarm.trigger { isFixed = true }
                let ring = Ring(
                    event: object.uid ?? String(object.id),
                    recurrenceID: isFixed ? nil : occurrence.recurrenceID.rawValue, date: time.date)
                // By start, so for a fixed date this ends on the first occurrence after it.
                if let known = rings[ring], !isFixed || known.occurrence.start >= time.date { continue }
                rings[ring] = at(time.date, template, occurrence)
            }
        }
    }

    private var ownHosts: Set<String> { Set(logins.values.compactMap(\.host)) }

    /// Everything but the moment, or nil when this occurrence does not ring.
    private func template(
        _ occurrence: ICalOccurrence, of candidate: CalendarReminderCandidate, login: Login
    ) -> EventReminder? {
        let component = occurrence.component
        let details = CalendarEvent.Details(component)
        guard details.status != .cancelled else { return nil }
        if case .task(isCompleted: true, _) = details.kind { return nil }
        let answer =
            login.addresses.isEmpty
            ? candidate.object.ownPartstat?.uppercased()
            : ICalEvent(component: component).attendees
                .first { $0.email.map(login.addresses.contains) ?? false }?.partstat?.rawValue
        guard answer != ICalPartstat.declined.rawValue else { return nil }

        let untitled =
            details.kind == .event ? String(localized: "Untitled event") : String(localized: "Untitled task")
        return EventReminder(
            occurrence: .init(
                loginId: candidate.loginId, objectId: candidate.object.id,
                recurrenceID: occurrence.recurrenceID.rawValue, start: occurrence.start),
            uid: candidate.object.uid, fireDate: occurrence.start,
            title: details.title.allSatisfy(\.isWhitespace) ? untitled : details.title, body: "",
            joinURL: CallLink.find(in: component, ownHosts: ownHosts),
            sourceMessage: EventMessageLink.messageId(in: component, ownHosts: ownHosts),
            lateReply: details.kind == .event
                ? .init(component, own: login.addresses, accounts: login.accounts) : nil)
    }

    private func at(_ date: Date, _ template: EventReminder, _ occurrence: ICalOccurrence) -> EventReminder {
        var reminder = template
        reminder.fireDate = date
        let location = ICalEvent(component: occurrence.component).location?
            .split(whereSeparator: \.isNewline).joined(separator: ", ")
        reminder.body = [when(occurrence, seen: date), location ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        return reminder
    }

    /// The times, and the day unless the reminder comes on that day.
    private func when(_ occurrence: ICalOccurrence, seen: Date) -> String {
        let style = Date.FormatStyle(
            date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let labels = CalendarGridLabels(calendar: calendar, locale: locale)
        let times =
            occurrence.start == occurrence.end
            ? labels.time(occurrence.start)
            : labels.times(.init(start: occurrence.start, end: occurrence.end, isAllDay: occurrence.isAllDay))
        guard !calendar.isDate(occurrence.start, inSameDayAs: seen) else { return times }
        return "\(occurrence.start.formatted(style.weekday(.abbreviated).day().month(.abbreviated))), \(times)"
    }
}

extension ICalAlarm {
    /// An email alarm is the server's to send, and an unknown kind is nobody's to guess.
    fileprivate nonisolated var ringsHere: Bool { action == .display || action == .audio }

    /// How long before the start or end it can go off, in seconds.
    fileprivate nonisolated var longestBefore: TimeInterval {
        switch trigger {
        case .beforeOrAfterStart(let distance), .beforeOrAfterEnd(let distance):
            min(max(0, -distance.length), ReminderPlanner.farthestBefore)
        case .at: ReminderPlanner.farthestBefore
        case nil: 0
        }
    }

    fileprivate nonisolated var longestAfter: TimeInterval {
        let repeated = repetitions.map { Double(min($0.count, 100)) * $0.interval.length } ?? 0
        switch trigger {
        case .beforeOrAfterStart(let distance), .beforeOrAfterEnd(let distance):
            return min(max(0, distance.length + repeated), ReminderPlanner.farthestAfter)
        case .at: return ReminderPlanner.farthestAfter
        case nil: return 0
        }
    }
}

extension ICalDuration {
    fileprivate nonisolated var length: TimeInterval { Double(days) * 86_400 + Double(seconds) }
}
